"""The audio state of a work's recordings, and the order it gives them (C46).

Every recording listed for a work has one audio state, kept by the engine and
read by every client:

``unknown``
    Nobody has looked for its audio yet.
``checking``
    The engine is looking for it now.
``playable``
    Its audio was found (:mod:`shared.classic.resolver`).
``partial``, ``unresolved``, ``needs_selection``, ``unavailable``
    It was looked for and did not play as one recording.

A work's list puts complete recordings first and, within each completeness,
the playable ones before those nobody has checked, and those before the ones
that failed. When a list is read, the engine checks the first complete
recordings nobody has checked yet, in that order, until enough of them play
(:class:`AudioChecks`). A client never ranks recordings itself: it shows the
order and the state it is given and asks again while anything is ``checking``.
"""

from __future__ import annotations

import logging
import threading
from concurrent.futures import ThreadPoolExecutor
from typing import Any, Callable, Optional

logger = logging.getLogger(__name__)

PLAYABLE = frozenset({"playable", "resolved"})
UNCHECKED = frozenset({"unknown", "checking"})

# Complete recordings that should play at the top of a work's list.
PLAYABLE_GOAL = 3
# Complete recordings checked for one work at most, before the listener asks.
CHECK_DEPTH = 6

_COMPLETENESS = {"complete": 0, "partial": 1, "excerpt": 2}


def _rank(status: str) -> int:
    if status in PLAYABLE:
        return 0
    return 1 if status in UNCHECKED else 2


def status_of(recording: dict[str, Any]) -> str:
    return str((recording.get("audio_status") or {}).get("status") or "unknown")


def ordered(recordings: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Complete first; within each, playable, then unchecked, then failed. Ties keep their order."""
    return [
        rec for _, rec in sorted(
            enumerate(recordings),
            key=lambda item: (
                bool(item[1].get("is_compilation")),
                _COMPLETENESS.get(str(item[1].get("completeness")), 3),
                _rank(status_of(item[1])),
                item[0],
            ),
        )
    ]


def _checkable(recording: dict[str, Any]) -> bool:
    return (
        recording.get("completeness") == "complete"
        and not recording.get("is_compilation")
        and not recording.get("is_excerpt")
        and recording.get("source") != "local"
    )


class AudioChecks:
    """Looks for the audio of a work's first complete recordings in the background."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._checking: set[str] = set()
        self._works: set[str] = set()
        self._pool: Optional[ThreadPoolExecutor] = None

    def checking(self, recording_ids: list[str]) -> set[str]:
        with self._lock:
            return self._checking & set(recording_ids)

    def attach(self, recordings: list[dict[str, Any]], *, catalogue: Any) -> list[dict[str, Any]]:
        """Each recording with its audio state, in the order the states give them."""
        ids = [r["id"] for r in recordings]
        statuses = catalogue.get_recording_statuses(ids)
        busy = self.checking(ids)
        for rec in recordings:
            if rec.get("source") == "local":
                continue
            rec["audio_status"] = {"status": "checking"} if rec["id"] in busy else statuses.get(rec["id"], {"status": "unknown"})
        return ordered(recordings)

    def _plan(self, recordings: list[dict[str, Any]]) -> list[dict[str, Any]]:
        """The complete recordings still to check, in list order, so that enough of them play."""
        complete = [r for r in recordings if _checkable(r)]
        playing = sum(1 for r in complete if status_of(r) in PLAYABLE)
        unchecked = [r for r in complete[:CHECK_DEPTH] if status_of(r) == "unknown"]
        return unchecked if playing < PLAYABLE_GOAL else []

    def start(
        self,
        work: dict[str, Any],
        recordings: list[dict[str, Any]],
        *,
        catalogue: Any,
        get_downloader: Optional[Callable[..., Any]],
    ) -> None:
        plan = self._plan(recordings)
        if not plan:
            return
        with self._lock:
            if work["id"] in self._works:
                return
            self._works.add(work["id"])
            self._checking |= {r["id"] for r in plan}
            if self._pool is None:
                self._pool = ThreadPoolExecutor(max_workers=2, thread_name_prefix="classic-audio")
            pool = self._pool
        pool.submit(self._run, work, plan, recordings, catalogue, get_downloader)

    def _run(
        self,
        work: dict[str, Any],
        plan: list[dict[str, Any]],
        recordings: list[dict[str, Any]],
        catalogue: Any,
        get_downloader: Optional[Callable[..., Any]],
    ) -> None:
        from shared.classic import resolver

        playing = sum(1 for r in recordings if _checkable(r) and status_of(r) in PLAYABLE)
        try:
            for rec in plan:
                if playing >= PLAYABLE_GOAL:
                    break
                try:
                    result = resolver.resolve_recording(work, rec, catalogue=catalogue, get_downloader=get_downloader)
                    if result.get("status") in PLAYABLE:
                        playing += 1
                except Exception as exc:
                    logger.info("Classic audio check failed for %s: %s", rec.get("id"), exc)
                finally:
                    with self._lock:
                        self._checking.discard(rec["id"])
        finally:
            with self._lock:
                self._checking -= {r["id"] for r in plan}
                self._works.discard(work["id"])


checks = AudioChecks()
