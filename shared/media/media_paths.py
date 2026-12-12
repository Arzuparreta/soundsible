"""Where the media channel serves a Ref's bytes and artwork, and the ids it can trust.

The engine writes these paths into what it answers (Pages, Sync, plans)
without any credential: a client that needs one (a player that cannot send a
cookie or a header) appends its own media key as ``?key=``
(`shared/identity/media_keys.py`). Paths are relative to the engine's origin.
"""

from __future__ import annotations

from typing import Optional

from shared.identity import signing
from shared.refs import Ref, opaque, unpack

PREFIX = "/api/v1/media/"

# Layouts of the ids below; a new layout gets a new number. A signed id is
# layout 1. A catalog_track is either a known preview (1) or a recording
# described by the catalog (2), with additional layouts below.
_SIGNED = 1
_PREVIEW = 1
_RECORDING = 2
_AMBIGUOUS_RECORDING = 3
_CLASSIFIED_PREVIEW = 4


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


def remote_artwork(url: object) -> Optional[str]:
    """A remote picture through the engine, or None for anything that is not an http(s) URL."""
    if isinstance(url, str) and url.startswith(("https://", "http://")):
        try:
            return image_path(url)
        except ValueError:
            return None
    return None


def catalog_track_ref(video_id: str, title: str = "", artist: str = "", duration: Optional[float] = None,
                      *, source_kind: Optional[str] = None) -> Ref:
    """A recording the catalog knows by its preview (a search row, a Radio item), outside the collection."""
    if source_kind:
        return Ref("catalog_track", opaque(_CLASSIFIED_PREVIEW, video_id, title, artist, duration, source_kind))
    return Ref("catalog_track", opaque(_PREVIEW, video_id, title, artist, duration))


def catalog_recording_ref(title: str, artist: str, duration: Optional[float],
                          evidence: Optional[dict] = None, *, ambiguous: bool = False) -> Ref:
    """A recording the catalog knows only by its description and identifiers.

    Which audio plays it is decided when the media path is opened
    (`catalog_resolution`), exactly as `/api/catalog/resolve` decides it.
    """
    clean = {key: str(value) for key, value in sorted((evidence or {}).items()) if value}
    layout = _AMBIGUOUS_RECORDING if ambiguous else _RECORDING
    return Ref("catalog_track", opaque(layout, title, artist, duration, clean))


def _seconds(value: object) -> bool:
    return value is None or (isinstance(value, (int, float)) and not isinstance(value, bool))


def catalog_track_source(ident: str) -> Optional[dict]:
    """What a catalog_track id names: ``{"title", "artist", "duration"}`` and either
    ``"video_id"`` (a preview) or ``"evidence"`` (a described recording); None otherwise.

    Nothing in it is signed: a video id only ever plays that video, and a
    description is matched like a search, so a client gains nothing by writing one.
    """
    try:
        parts = unpack(ident)
    except ValueError:
        return None
    if not parts:
        return None
    if (parts[0], len(parts)) in ((_PREVIEW, 5), (_CLASSIFIED_PREVIEW, 6)):
        _, video_id, title, artist, duration, *classification = parts
        if all(isinstance(text, str) for text in (video_id, title, artist, *classification)) and _seconds(duration):
            source = {"video_id": video_id, "title": title, "artist": artist, "duration": duration}
            if classification:
                source["playback_source_kind"] = classification[0]
            return source
    elif len(parts) == 5 and parts[0] in (_RECORDING, _AMBIGUOUS_RECORDING):
        layout, title, artist, duration, evidence = parts
        if isinstance(title, str) and isinstance(artist, str) and _seconds(duration) and isinstance(evidence, dict):
            source = {"title": title, "artist": artist, "duration": duration,
                      "evidence": {str(k): str(v) for k, v in evidence.items()}}
            if layout == _AMBIGUOUS_RECORDING:
                source["ambiguous"] = True
            return source
    return None
