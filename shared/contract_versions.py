"""Which public contract majors this engine serves (Q5, Q8).

The public contract lives under ``/api/v<major>/``; the routes today's Android
bundle and iOS app reach without a prefix are major 0. Each app is built for
one major and says which in the ``X-Soundsible-Contract`` header. When the
header is absent, a versioned path names its major and an unversioned path
uses major 0. The engine serves its current major and the
previous one. Only the owner starts a new major (see
``docs/internal/platform/CONTRACT.md``).
"""

from __future__ import annotations

import re
from typing import Optional

#: The newest major this engine speaks.
CURRENT_MAJOR = 1
#: Every major this engine answers: the current one and the one before it.
SERVED_MAJORS = tuple(range(max(0, CURRENT_MAJOR - 1), CURRENT_MAJOR + 1))

HEADER = "X-Soundsible-Contract"
_PREFIX = re.compile(r"/api/v([0-9]{1,4})/")


def requested_major(value: Optional[str], path: str = "") -> Optional[int]:
    """The declared major, then the path's major, then 0; None for a bad header."""
    if value is None or not value.strip():
        return path_major(path) or 0
    text = value.strip()
    if not text.isascii() or not text.isdigit() or len(text) > 4:
        return None
    return int(text)


def path_major(path: str) -> Optional[int]:
    match = _PREFIX.match(path)
    return int(match[1]) if match else None


def verdict(major: int) -> str:
    """What a client built for ``major`` must do: nothing, update itself, or ask for a newer engine."""
    if major in SERVED_MAJORS:
        return "ok"
    return "update_engine" if major > CURRENT_MAJOR else "update_app"
