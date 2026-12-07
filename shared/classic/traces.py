"""Structured resolution observability traces for Soundsible Classic (C19).

Every Classic resolution (catalogue match, interpretation grouping,
release-to-YouTube-Music album matching, and Q2 choices offered/taken) emits a
trace written both as JSONL (`<log_dir>/classic-resolution.jsonl`) and stored in
`classic_catalogue.db` so the maintainer can inspect any decision from the UI
and feed C0 measurements.
"""

from __future__ import annotations

import json
import logging
import threading
import time
import uuid
from pathlib import Path
from typing import Any, Optional

from shared.runtime import get_log_dir

logger = logging.getLogger(__name__)

TRACE_FILENAME = "classic-resolution.jsonl"
_JSONL_LOCK = threading.Lock()
_MAX_JSONL_BYTES = 5 * 1024 * 1024


def trace_log_path() -> Path:
    return get_log_dir() / TRACE_FILENAME


def _append_jsonl(entry: dict[str, Any]) -> None:
    path = trace_log_path()
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        line = json.dumps(entry, ensure_ascii=False, separators=(",", ":")) + "\n"
        with _JSONL_LOCK:
            if path.exists() and path.stat().st_size > _MAX_JSONL_BYTES:
                rotated = path.with_suffix(".jsonl.1")
                if rotated.exists():
                    rotated.unlink()
                path.replace(rotated)
            with open(path, "a", encoding="utf-8") as handle:
                handle.write(line)
    except OSError as exc:
        logger.debug("Classic trace JSONL write skipped: %s", exc)


def record_trace(
    *,
    kind: str,
    outcome: str,
    reason: str = "",
    work_id: Optional[str] = None,
    recording_id: Optional[str] = None,
    sources_tried: Optional[list[str]] = None,
    candidates: Optional[list[dict[str, Any]]] = None,
    choices_offered: Optional[list[dict[str, Any]]] = None,
    choice_taken: Optional[dict[str, Any]] = None,
    extra: Optional[dict[str, Any]] = None,
    catalogue: Any = None,
) -> dict[str, Any]:
    """Persist one structured Classic resolution trace and return it."""
    trace_id = f"trace:{uuid.uuid4().hex[:16]}"
    entry: dict[str, Any] = {
        "trace_id": trace_id,
        "timestamp": round(time.time(), 3),
        "kind": kind,
        "work_id": work_id,
        "recording_id": recording_id,
        "sources_tried": list(sources_tried or []),
        "candidates": list(candidates or [])[:40],
        "outcome": outcome,
        "reason": reason,
        "choices_offered": list(choices_offered or []),
        "choice_taken": choice_taken,
        "extra": dict(extra or {}),
    }
    _append_jsonl(entry)
    try:
        if catalogue is None:
            from shared.classic.catalogue import get_catalogue_store

            catalogue = get_catalogue_store()
        catalogue.save_trace(entry)
    except Exception as exc:
        logger.debug("Classic trace SQLite store skipped: %s", exc)
    return entry
