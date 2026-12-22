"""The visitor identities the station resolves streams with.

YouTube hands every anonymous client a `visitor_data` value, and signs stream
URLs for it. About one value in four is limited: the CDN serves the first MiB of
any song resolved with it and answers 403 to everything after. It is a property
of the value and not of the video: measured on 2026-12-22, 17 of 68 values
completed 0 of 68 songs, the others completed all of theirs, and none changed
in the time it was watched (docs/internal/performance/fast-resolution.md).

So the station keeps a few values that have already served bytes past that
point, instead of drawing a new one for each song and learning the answer when
someone is listening.
"""

from __future__ import annotations

import json
import logging
import re
import threading
import time
from collections import deque
from dataclasses import dataclass
from typing import Any, Optional

import requests

from . import innertube
from .ytdlp import yt_proxy

logger = logging.getLogger(__name__)

_URL = "https://www.youtube.com/sw.js_data"
TTL_SEC = 3600
#: Verified values kept ready: one in use, and spares for when it is refused.
TARGET = 3
#: Where a limited value stops. Anything past the first MiB tells them apart.
PROBE_OFFSET = 1536 * 1024
#: Values tried per refill. With one in four limited, all of them failing by
#: chance is a 1-in-65000 event; it means something else is wrong.
_REFILL_ATTEMPTS = 8
_FETCH_RETRY_SEC = 60
#: This many refusals inside the window is not bad luck with one value, it is
#: YouTube refusing the station: stop asking for a while.
_STORM = 6
_STORM_WINDOW_SEC = 60


@dataclass
class Visitor:
    value: str
    expires: float
    verified: bool = False


class VisitorPool:
    """Visitors for one egress. A value is only good from the address it was issued to."""

    def __init__(self) -> None:
        self._lock = threading.Condition()
        self._egress: Optional[str] = None
        self._visitors: list[Visitor] = []
        self._retry_at = 0.0
        self._fetching = False
        self._refilling = False
        self._refusals: deque[float] = deque(maxlen=_STORM)
        self._counts = {"fetched": 0, "verified": 0, "limited": 0, "rejected": 0}

    # ── What resolution uses ─────────────────────────────────────────────────

    def take(self, wait: float = 4.0) -> Optional[str]:
        """The best value there is, fetching one when there is none.

        Callers that arrive while the first value is being fetched wait for that
        one: it takes a tenth of a second, and their alternative is a full
        extraction. None means this path is resting and yt-dlp should be asked.
        """
        deadline = time.monotonic() + wait
        with self._lock:
            while True:
                self._expire()
                if self._visitors:
                    return max(self._visitors, key=lambda visitor: visitor.verified).value
                now = time.monotonic()
                if now < self._retry_at:
                    return None
                if not self._fetching:
                    self._fetching = True
                    egress = self._egress
                    break
                if now >= deadline or not self._lock.wait(deadline - now):
                    return None
        value, answered = None, False
        try:
            value = _fetch()
            answered = True
        finally:
            with self._lock:
                self._fetching = False
                if value:
                    self._add(value, egress)
                elif answered:  # and not a caller who gave up while waiting
                    self._retry_at = time.monotonic() + _FETCH_RETRY_SEC
                self._lock.notify_all()
        return value

    def confirm(self, value: Optional[str]) -> None:
        """The CDN served bytes past the limit to a stream of this visitor."""
        with self._lock:
            for visitor in self._visitors:
                if visitor.value == value and not visitor.verified:
                    visitor.verified = True
                    self._counts["verified"] += 1

    def reject(self, value: Optional[str], *, limited: bool = False) -> None:
        """Stop using a value. Rejecting one already replaced changes nothing."""
        with self._lock:
            kept = [visitor for visitor in self._visitors if visitor.value != value]
            if len(kept) == len(self._visitors):
                return
            self._visitors = kept
            self._counts["limited" if limited else "rejected"] += 1
            now = time.monotonic()
            self._refusals.append(now)
            if len(self._refusals) == _STORM and now - self._refusals[0] < _STORM_WINDOW_SEC:
                logger.warning("[Visitors] %d refusals within a minute; resting the direct path", _STORM)
                self._retry_at = now + _FETCH_RETRY_SEC
                self._refusals.clear()

    # ── Keeping spares ───────────────────────────────────────────────────────

    def refill(self, video_id: str) -> None:
        """Bring the pool back to `TARGET` verified values, in the background.

        `video_id` is the song just resolved: the probe needs a real one, and
        asking for what the listener already asked for tells YouTube nothing new.
        """
        with self._lock:
            self._expire()
            if self._refilling or time.monotonic() < self._retry_at or self._ready() >= TARGET:
                return
            self._refilling = True
        try:
            threading.Thread(target=self._refill, args=(video_id,), name="visitor-refill", daemon=True).start()
        except BaseException:
            with self._lock:
                self._refilling = False
            raise

    def _refill(self, video_id: str) -> None:
        try:
            with self._lock:
                unverified = [visitor.value for visitor in self._visitors if not visitor.verified]
            for value in unverified:
                self._judge(value, video_id)
            for _ in range(_REFILL_ATTEMPTS):
                with self._lock:
                    if self._ready() >= TARGET or time.monotonic() < self._retry_at:
                        return
                    egress = self._egress
                value = _fetch()
                if value is None:
                    return
                with self._lock:
                    self._add(value, egress)
                if self._judge(value, video_id) is None:
                    return  # this song cannot tell; the next one may
        except Exception:
            logger.debug("[Visitors] refill failed", exc_info=True)
        finally:
            with self._lock:
                self._refilling = False

    def _judge(self, value: str, video_id: str) -> Optional[bool]:
        verdict = probe(value, video_id)
        if verdict:
            self.confirm(value)
        elif verdict is False:
            self.reject(value, limited=True)
        return verdict

    # ── Under the lock ───────────────────────────────────────────────────────

    def _add(self, value: str, egress: Optional[str]) -> None:
        """Keep a value fetched over `egress`, unless the station has moved since."""
        self._counts["fetched"] += 1
        self._expire()
        if egress == self._egress and all(visitor.value != value for visitor in self._visitors):
            self._visitors.append(Visitor(value, time.monotonic() + TTL_SEC))

    def _ready(self) -> int:
        return sum(visitor.verified for visitor in self._visitors)

    def _expire(self) -> None:
        egress = yt_proxy()
        if egress != self._egress:
            self._egress, self._visitors, self._retry_at = egress, [], 0.0
            self._refusals.clear()
        now = time.monotonic()
        self._visitors = [visitor for visitor in self._visitors if visitor.expires > now]

    # ── Observation ──────────────────────────────────────────────────────────

    def stats(self) -> dict[str, Any]:
        with self._lock:
            return {
                "available": len(self._visitors), "ready": self._ready(),
                "resting": time.monotonic() < self._retry_at, **self._counts,
            }

    def reset(self) -> None:
        with self._lock:
            self._egress, self._visitors, self._retry_at = None, [], 0.0
            self._refusals.clear()
            self._counts = dict.fromkeys(self._counts, 0)


def _parse(payload: str) -> Optional[str]:
    """Pull the visitor identifier out of the sw.js_data envelope."""
    body = payload.lstrip()
    if body.startswith(")]}'"):
        body = body.split("\n", 1)[-1]
    try:
        def walk(node: Any) -> Optional[str]:
            if isinstance(node, str) and len(node) > 20 and node[:2] in ("Cg", "Ch", "Cs"):
                return node
            if isinstance(node, list):
                for child in node:
                    found = walk(child)
                    if found:
                        return found
            return None

        found = walk(json.loads(body))
        if found:
            return found
    except Exception:
        pass
    match = re.search(r'"(C[a-zA-Z0-9_%-]{20,140})"', payload)
    return match.group(1) if match else None


def _fetch() -> Optional[str]:
    try:
        response = innertube.session().get(
            _URL, headers={"User-Agent": "Mozilla/5.0"}, timeout=(3, 5), proxies=innertube.proxies(),
        )
        response.raise_for_status()
        return _parse(response.text)
    except requests.RequestException as exc:
        logger.debug("[Visitors] fetch failed: %s", type(exc).__name__)
        return None


def probe(value: str, video_id: str) -> Optional[bool]:
    """Whether the CDN serves this visitor a whole song; None when unknown."""
    try:
        chosen = innertube.pick_audio(innertube.player(video_id, value))
    except innertube.VisitorRejected:
        return False
    except innertube.InnertubeError:
        return None
    if int(chosen["contentLength"]) <= PROBE_OFFSET + 1:
        return None
    try:
        with innertube.session().get(
            chosen["url"], headers={"Range": f"bytes={PROBE_OFFSET}-{PROBE_OFFSET + 1}"},
            timeout=(3, 5), proxies=innertube.proxies(), stream=True,
        ) as response:
            return True if response.status_code == 206 else False if response.status_code == 403 else None
    except requests.RequestException:
        return None


pool = VisitorPool()
