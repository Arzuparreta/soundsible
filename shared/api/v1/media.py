"""The media channel: a Ref's audio bytes and artwork, resolved when opened.

`GET /api/v1/media/<ref>` answers audio, with `Range`; `GET /api/v1/media/<ref>/artwork`
answers the Ref's picture; `GET /api/v1/media/image/<id>` draws a remote
picture the engine signed. The path never changes for a Ref: what it resolves
to (a downloaded file, a preview, a podcast enclosure) is decided at the moment
it is opened, so a URL listed an hour ago still plays.

A caller is identified like everywhere else (session cookie, bearer token) or
by its device's media key in `?key=` (`shared/media_keys.py`), which nothing
outside this channel accepts. The base resolves `item`, `album`, `playlist`
and `catalog_track`; products register their kinds in `shared.product_hooks`.
"""

from __future__ import annotations

from flask import Blueprint, jsonify, make_response

from shared import media_paths, product_hooks
from shared.refs import Ref

media_bp = Blueprint("media_v1", __name__)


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
    return _finish(resolver(parsed.id) if resolver else _not_found())


@media_bp.route("/api/v1/media/<ref>/artwork", methods=["GET"])
def artwork(ref: str):
    parsed = _parse(ref)
    resolver = product_hooks.media_artwork(parsed.kind) if parsed else None
    return _finish(resolver(parsed.id) if resolver else _not_found())


@media_bp.route("/api/v1/media/image/<ident>", methods=["GET"])
def image(ident: str):
    url = media_paths.signed_value("image", ident)
    handler = product_hooks.media_image()
    return _finish(handler(url) if url and handler else _not_found())


# --- What the base resolves -------------------------------------------------


def _library_track(item_id: str):
    from shared.user_cores import get_library, get_track_by_id

    lib = get_library()
    return lib, get_track_by_id(lib, item_id)


def _preview_source(lib, item_id: str) -> str | None:
    from shared.collection import Collection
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
    from shared.api.routes.playback import get_track_cover, preview_cover_redirect

    lib, track = _library_track(item_id)
    if track is not None:
        return get_track_cover(track.id)
    video_id = _preview_source(lib, item_id)
    return preview_cover_redirect(video_id) if video_id else _not_found()


def _album_artwork(album_id: str):
    from shared.api.routes.playback import get_track_cover
    from shared.user_cores import get_library

    lib = get_library()
    album = lib.db.get_album(album_id) if lib.db else None
    return get_track_cover(album["cover_track_id"]) if album and album.get("cover_track_id") else _not_found()


def _playlist_artwork(playlist_id: str):
    from shared.api.routes.playback import get_track_cover
    from shared.user_cores import get_library

    lib = get_library()
    lib.refresh_if_stale()
    metadata = lib.metadata
    name = metadata.playlist_named_by(playlist_id) if metadata else None
    if name is None:
        return _not_found()
    cover = metadata.get_playlist_cover_track_id(name) or next(iter(metadata.playlists[name]), None)
    return _item_artwork(cover) if cover else _not_found()


def _catalog_track_audio(ident: str):
    from shared.api.routes.playback import preview_stream_proxy

    video_id = media_paths.catalog_track_source(ident)
    return preview_stream_proxy(video_id) if video_id else _not_found()


def _catalog_track_artwork(ident: str):
    from shared.api.routes.playback import preview_cover_redirect

    video_id = media_paths.catalog_track_source(ident)
    return preview_cover_redirect(video_id) if video_id else _not_found()


product_hooks.register_media("item", audio=_item_audio, artwork=_item_artwork)
product_hooks.register_media("album", artwork=_album_artwork)
product_hooks.register_media("playlist", artwork=_playlist_artwork)
product_hooks.register_media("catalog_track", audio=_catalog_track_audio, artwork=_catalog_track_artwork)
