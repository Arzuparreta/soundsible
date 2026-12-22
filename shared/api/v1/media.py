"""The media channel: a Ref's audio bytes and artwork, resolved when opened.

`GET /api/v1/media/<ref>` answers audio, with `Range`; `GET /api/v1/media/<ref>/artwork`
answers the Ref's picture; `GET /api/v1/media/image/<id>` draws a remote
picture the engine signed. The path never changes for a Ref: what it resolves
to (a downloaded file, a preview, a podcast enclosure) is decided at the moment
it is opened, so a URL listed an hour ago still plays.

A caller is identified like everywhere else (session cookie, bearer token) or
by its device's media key in `?key=` (`shared/identity/media_keys.py`), which nothing
outside this channel accepts. The base resolves `item`, `album`, `playlist`
and `catalog_track`; products register their kinds in `shared.product_hooks`.
"""

from __future__ import annotations

from flask import Blueprint, jsonify, make_response

from shared.collection.refs import storage_id_from_ref
from shared.media import media_paths
from shared import product_hooks
from shared.refs import Ref

media_bp = Blueprint("media_v1", __name__)

IMAGE_CACHE_SEC = 30 * 24 * 3600


def _not_found():
    return jsonify(error="No media for this reference", code="media_not_found"), 404


def _finish(value):
    # The URL that fetched this may carry a credential: never pass it on as a
    # referrer, and never let a shared cache keep the answer.
    response = make_response(value)
    response.headers["Referrer-Policy"] = "no-referrer"
    if "private" not in (response.headers.get("Cache-Control") or ""):
        response.headers["Cache-Control"] = "private, no-store"
    return response


def _parse(text: str) -> Ref | None:
    try:
        return Ref.parse(text)
    except ValueError:
        return None


@media_bp.route("/api/v1/media/<ref>", methods=["GET"])
def audio(ref: str):
    parsed = _parse(ref)
    resolver = product_hooks.media_audio(parsed.kind) if parsed else None
    ident = _resolver_id(parsed)
    return _finish(resolver(ident) if resolver and ident else _not_found())


@media_bp.route("/api/v1/media/<ref>/artwork", methods=["GET"])
def artwork(ref: str):
    parsed = _parse(ref)
    resolver = product_hooks.media_artwork(parsed.kind) if parsed else None
    ident = _resolver_id(parsed)
    return _finish(resolver(ident) if resolver and ident else _not_found())


def _resolver_id(ref: Ref | None) -> str | None:
    if ref is None:
        return None
    return storage_id_from_ref(ref.kind, ref.id) if ref.kind in {"item", "file"} else ref.id


@media_bp.route("/api/v1/media/image/<ident>", methods=["GET"])
def image(ident: str):
    url = media_paths.signed_value("image", ident)
    handler = product_hooks.media_image()
    response = _finish(handler(url) if url and handler else _not_found())
    if response.status_code in (200, 206, 304):
        # The path is a signature over one picture's URL, so it never comes to
        # name another one. A month is what the engine itself keeps it for.
        response.headers["Cache-Control"] = f"private, max-age={IMAGE_CACHE_SEC}, immutable"
    return response


# --- What the base resolves -------------------------------------------------


def _library_track(item_id: str):
    from shared.collection.user_cores import get_item_track, get_library

    lib = get_library()
    return lib, get_item_track(lib, item_id)


def _preview_source(lib, item_id: str) -> str | None:
    from shared.collection.items import Collection
    from shared.url_utils import validate_youtube_video_id

    for key in Collection(lib.db).keys_of(item_id) if lib.db else ():
        if key.startswith("yt:") and validate_youtube_video_id(key[3:]):
            return key[3:]
    return None


def _item_audio(item_id: str):
    """A downloaded file when there is one, otherwise the saved song's preview."""
    from shared.api.routes.playback import preview_stream_proxy, stream_local_track

    lib, track = _library_track(item_id)
    if track is not None:
        return stream_local_track(track.id)
    video_id = _preview_source(lib, item_id)
    return preview_stream_proxy(video_id) if video_id else _not_found()


def _item_artwork(item_id: str):
    from shared.api.routes.playback import get_track_cover

    lib, track = _library_track(item_id)
    if track is not None:
        return get_track_cover(track.id)
    video_id = _preview_source(lib, item_id)
    return _preview_artwork(video_id)


def _album_artwork(album_id: str):
    from shared.api.routes.playback import get_track_cover
    from shared.collection.user_cores import get_library

    lib = get_library()
    album = lib.db.get_album(album_id) if lib.db else None
    return get_track_cover(album["cover_track_id"]) if album and album.get("cover_track_id") else _not_found()


def _playlist_artwork(playlist_id: str):
    from shared.collection.user_cores import get_library

    lib = get_library()
    lib.refresh_if_stale()
    metadata = lib.metadata
    name = metadata.playlist_named_by(playlist_id) if metadata else None
    if name is None:
        return _not_found()
    cover = metadata.get_playlist_cover_track_id(name) or next(iter(metadata.playlists[name]), None)
    return _item_artwork(cover) if cover else _not_found()


def _catalog_video(ident: str) -> str | None:
    """The preview that plays a catalog_track, matched now when the catalog only described it."""
    source = media_paths.catalog_track_source(ident)
    if source is None:
        return None
    if "video_id" in source:
        return source["video_id"]
    from shared import catalog_resolution
    from shared.collection.items import Collection
    from shared.acquisition.download_pump import get_downloader
    from shared.identity.user_context import current_user_id

    evidence = source["evidence"]
    if evidence.get("deezer_id") and current_user_id():
        owned = Collection().owned_deezer_recording(evidence["deezer_id"])
        if owned:
            return owned[1]
    duration = int(source["duration"]) if source["duration"] else None
    best, _ = catalog_resolution.resolve_candidates(
        get_downloader, source["artist"], source["title"], duration, external_ids=evidence,
        recording_ambiguous=source.get("ambiguous", False))
    # A match that might be another version is not played on anyone's behalf.
    if not best or best.get("confidence_reason") in {"ambiguous_recording", "other_version"}:
        return None
    return best.get("id")


def _catalog_track_audio(ident: str):
    from shared.api.routes.playback import preview_stream_proxy

    video_id = _catalog_video(ident)
    return preview_stream_proxy(video_id) if video_id else _not_found()


def _catalog_track_artwork(ident: str):
    source = media_paths.catalog_track_source(ident)
    video_id = source.get("video_id") if source else None
    return _preview_artwork(video_id)


def _preview_artwork(video_id: str | None):
    from shared.url_utils import validate_youtube_video_id

    handler = product_hooks.media_image()
    if not handler or not video_id or not validate_youtube_video_id(video_id):
        return _not_found()
    return handler(f"https://img.youtube.com/vi/{video_id}/mqdefault.jpg")


def _file_audio(file_id: str):
    from shared.api.routes.playback import stream_local_track

    return stream_local_track(file_id)


def _file_artwork(file_id: str):
    from shared.api.routes.playback import get_track_cover

    return get_track_cover(file_id)


product_hooks.register_media("item", audio=_item_audio, artwork=_item_artwork)
product_hooks.register_media("file", audio=_file_audio, artwork=_file_artwork)
product_hooks.register_media("album", artwork=_album_artwork)
product_hooks.register_media("playlist", artwork=_playlist_artwork)
product_hooks.register_media("catalog_track", audio=_catalog_track_audio, artwork=_catalog_track_artwork)
