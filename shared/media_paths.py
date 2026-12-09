"""Where the media channel serves a Ref's bytes and artwork, and the ids it can trust.

The engine writes these paths into what it answers (Pages, Sync, plans)
without any credential: a client that needs one (a player that cannot send a
cookie or a header) appends its own media key as ``?key=``
(`shared/media_keys.py`). Paths are relative to the engine's origin.
"""

from __future__ import annotations

from typing import Optional

from shared import signing
from shared.refs import Ref, opaque, unpack

PREFIX = "/api/v1/media/"

# Layout version of the signed ids below; a new layout gets a new number.
_SIGNED = 1


def audio_path(ref: Ref | str) -> str:
    return f"{PREFIX}{ref}"


def artwork_path(ref: Ref | str) -> str:
    return f"{PREFIX}{ref}/artwork"


def signed_id(purpose: str, value: str) -> str:
    """An opaque id that carries ``value`` and proves the engine minted it."""
    return opaque(_SIGNED, value, signing.sign(purpose, value))


def signed_value(purpose: str, ident: str) -> Optional[str]:
    """The value :func:`signed_id` packed for ``purpose``, or None for anything else."""
    try:
        parts = unpack(ident)
    except ValueError:
        return None
    if len(parts) != 3 or parts[0] != _SIGNED or not isinstance(parts[1], str):
        return None
    return parts[1] if signing.verify(purpose, parts[1], parts[2]) else None


def image_path(url: str) -> str:
    """A remote picture, fetched, sized and cached by the engine."""
    return f"{PREFIX}image/{signed_id('image', url)}"


def catalog_track_ref(video_id: str) -> Ref:
    """A recording known to the catalog but not in the collection (a Radio preview)."""
    return Ref("catalog_track", opaque(_SIGNED, video_id))


def catalog_track_source(ident: str) -> Optional[str]:
    try:
        parts = unpack(ident)
    except ValueError:
        return None
    return parts[1] if len(parts) == 2 and parts[0] == _SIGNED and isinstance(parts[1], str) else None
