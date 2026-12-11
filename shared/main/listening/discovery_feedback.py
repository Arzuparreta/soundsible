"""The shared mutation and command references for Discover feedback."""

from __future__ import annotations

from shared import refs
from shared.identity import signing
from shared.identity.user_context import require_user_id
from shared.main.listening.discovery_common import _invalidate_personalized_cache
from shared.main.listening.discovery_intelligence import (
    _extract_artist_fields,
    record_less_from_artist,
    record_not_interested,
    undo_discovery_feedback,
)
from shared.music_identity import recording_ids
from shared.refs import Ref
from shared.text_utils import fold_text

SONG_REF_KIND = "discovery_song"
ARTIST_REF_KIND = "discovery_artist"
UNDO_REF_KIND = "discovery_feedback_undo"
_SONG_FIELDS = ("track_id", "youtube_id", "isrc", "mbid", "deezer_id", "artist", "title")


def record_feedback(verb: str, item: dict) -> str:
    """Apply one of the two supported signals and invalidate the account's feed."""
    record = {"not_interested": record_not_interested, "less_from_artist": record_less_from_artist}[verb]
    event_id = record(item)
    if event_id:
        _invalidate_personalized_cache()
    return event_id


def undo_feedback(event_id: str) -> bool:
    """Reverse a signal in the bound account and invalidate its feed."""
    undone = undo_discovery_feedback(event_id)
    if undone:
        _invalidate_personalized_cache()
    return undone


def _identifier(value: object) -> str:
    if isinstance(value, (str, int)) and not isinstance(value, bool):
        return str(value).strip()[:160]
    return ""


def _signed_ref(kind: str, token: str, *, account: str = "") -> Ref:
    return Ref(kind, f"{token}.{signing.sign(f'{kind}:{account}', token)}")


def feedback_ref(item: dict, *, artist: bool = False) -> Ref | None:
    """Mint a feedback target from recommendation facts, independent of playback."""
    name, artist_id = _extract_artist_fields(item)
    name = fold_text(name)
    try:
        if artist:
            artist_id = artist_id.lower()
            if artist_id or name:
                return _signed_ref(ARTIST_REF_KIND, refs.opaque(1, artist_id, name))
            return None

        external = item.get("external_ids")
        external = external if isinstance(external, dict) else {}
        identifiers = recording_ids(item)
        track_id = _identifier(item.get("track_id") or external.get("track_id"))
        youtube_id = _identifier(item.get("youtube_id") or external.get("youtube_id"))
        raw_title = item.get("title")
        title = fold_text(raw_title[:400]) if isinstance(raw_title, str) else ""
        ids = (track_id, youtube_id, *(identifiers.get(key, "") for key in ("isrc", "mbid", "deezer_id")))
        if any(ids) or (name and title):
            return _signed_ref(SONG_REF_KIND, refs.opaque(1, *ids, name, title))
    except ValueError:
        # Even the longest catalog metadata must fit in a standard Ref.
        return None
    return None


def _verified_token(ref: Ref, *, account: str = "") -> str | None:
    token, sep, signature = ref.id.rpartition(".")
    return token if sep and signing.verify(f"{ref.kind}:{account}", token, signature) else None


def feedback_target(ref: Ref) -> dict | None:
    token = _verified_token(ref)
    if token is None:
        return None
    fields = ("deezer_artist_id", "artist") if ref.kind == ARTIST_REF_KIND else _SONG_FIELDS
    try:
        version, *values = refs.unpack(token)
    except ValueError:
        return None
    if version != 1 or len(values) != len(fields) or not all(isinstance(value, str) for value in values):
        return None
    return dict(zip(fields, values))


def undo_ref(event_id: str) -> Ref:
    return _signed_ref(UNDO_REF_KIND, event_id, account=require_user_id())


def undo_feedback_target(ref: Ref) -> bool:
    event_id = _verified_token(ref, account=require_user_id())
    return event_id is not None and undo_feedback(event_id)
