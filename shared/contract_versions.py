"""Which public contract majors this engine serves (Q5, Q8).

The public contract lives under ``/api/v<major>/``; the routes today's Android
bundle and iOS app reach without a prefix are major 0. Each app is built for
one major and says which in the ``X-Soundsible-Contract`` header; a request
without it is a major-0 client. The engine serves its current major and the
previous one. Only the owner starts a new major (see
``docs/internal/platform/CONTRACT.md``).
"""

from __future__ import annotations

from typing import Optional

#: The newest major this engine speaks.
CURRENT_MAJOR = 1
#: Every major this engine answers: the current one and the one before it.
SERVED_MAJORS = tuple(range(max(0, CURRENT_MAJOR - 1), CURRENT_MAJOR + 1))

HEADER = "X-Soundsible-Contract"


def requested_major(value: Optional[str]) -> Optional[int]:
    """The major a request declared: 0 when it declared none, None when unreadable."""
    if value is None or not value.strip():
        return 0
    text = value.strip()
    if not text.isascii() or not text.isdigit() or len(text) > 4:
        return None
    return int(text)


def verdict(major: int) -> str:
    """What a client built for ``major`` must do: nothing, update itself, or ask for a newer engine."""
    if major in SERVED_MAJORS:
        return "ok"
    return "update_engine" if major > CURRENT_MAJOR else "update_app"
