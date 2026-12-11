"""The shared mutation and command references for Discover feedback."""

from __future__ import annotations

from shared import commands, components, refs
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

_SONG = "discovery_song"
_ARTIST = "discovery_artist"
_UNDO = "discovery_feedback_undo"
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
                return _signed_ref(_ARTIST, refs.opaque(1, artist_id, name))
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
            return _signed_ref(_SONG, refs.opaque(1, *ids, name, title))
    except ValueError:
        # Even the longest catalog metadata must fit in a standard Ref.
        return None
    return None


def _verified_token(ref: Ref, *, account: str = "") -> str:
    token, sep, signature = ref.id.rpartition(".")
    if not sep or not signing.verify(f"{ref.kind}:{account}", token, signature):
        raise commands.CommandError("Unknown discovery feedback reference", 404, "unknown_ref")
    return token


def _record_command(ref: Ref, _: commands.Args) -> dict:
    token = _verified_token(ref)
    fields = ("deezer_artist_id", "artist") if ref.kind == _ARTIST else _SONG_FIELDS
    try:
        version, *values = refs.unpack(token)
        if version != 1 or len(values) != len(fields) or not all(isinstance(value, str) for value in values):
            raise ValueError("Invalid discovery feedback payload")
    except ValueError as exc:
        raise commands.CommandError("Unknown discovery feedback reference", 404, "unknown_ref") from exc
    account = require_user_id()
    item = dict(zip(fields, values))
    verb = "less_from_artist" if ref.kind == _ARTIST else "not_interested"
    event_id = record_feedback(verb, item)
    if not event_id:
        return commands.result("unchanged")
    return commands.result("done", undo_ref=str(_signed_ref(_UNDO, event_id, account=account)))


def _undo_command(ref: Ref, _: commands.Args) -> dict:
    event_id = _verified_token(ref, account=require_user_id())
    if not undo_feedback(event_id):
        raise commands.CommandError("Unknown discovery feedback event", 404, "unknown_ref")
    return commands.result("done")


def register() -> None:
    refs.register_kinds(components.MAIN_COMPONENT, _SONG, _ARTIST, _UNDO)
    commands.register("not_interested", _SONG, _record_command)
    commands.register("less_from_artist", _ARTIST, _record_command)
    commands.register("undo_discovery_feedback", _UNDO, _undo_command)
