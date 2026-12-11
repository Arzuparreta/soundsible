"""Idempotency: a command sent twice with the same key runs once.

A client sends every command with an `Idempotency-Key` (a value it makes up,
such as a UUID, at most 128 URL-unreserved characters). The first attempt is
recorded with a fingerprint of the request; a repeat with the same request
gets the first answer back, a repeat with a different request is refused, and
a repeat while the first is still running is told so. Answers are kept for a
day; a server error is not kept, so the command can be retried, and an
attempt that never finished (the engine stopped under it) is given up after
ten minutes.
"""

from __future__ import annotations

import hashlib
import json
import re
import time
from dataclasses import dataclass
from typing import Optional

HEADER = "Idempotency-Key"
KEEP_SEC = 24 * 3600
#: Longer than any command runs: an album download reads one record, a plan takes seconds.
ABANDONED_SEC = 600
_KEY = re.compile(r"[A-Za-z0-9._~-]{8,128}")


def valid_key(value: Optional[str]) -> bool:
    return bool(value) and _KEY.fullmatch(value) is not None


def fingerprint(verb: str, body: object) -> str:
    return hashlib.sha256(json.dumps([verb, body], sort_keys=True, separators=(",", ":")).encode()).hexdigest()


@dataclass(frozen=True)
class Claim:
    """``fresh``: run the command. Otherwise ``replay`` holds the first answer, or ``conflict`` says why not."""

    fresh: bool
    replay: Optional[tuple[int, str]] = None
    conflict: Optional[str] = None


def claim(db, user_id: str, key: str, print_: str) -> Claim:
    now = time.time()
    held = db.claim_command_receipt(user_id, key, print_, now - KEEP_SEC, now - ABANDONED_SEC)
    if held is None:
        return Claim(fresh=True)
    held_print, status, body = held
    if held_print != print_:
        return Claim(fresh=False, conflict="idempotency_key_reused")
    if status is None:
        return Claim(fresh=False, conflict="command_in_progress")
    return Claim(fresh=False, replay=(int(status), body or "{}"))


def settle(db, user_id: str, key: str, status: int, body: str) -> None:
    """Keep the answer to replay, unless the engine failed: then the key may run again."""
    if status >= 500:
        db.release_command_receipt(user_id, key)
    else:
        db.settle_command_receipt(user_id, key, status, body)
