"""
Car-friendly browse and playback metadata routes.

These routes intentionally expose a small, stable tree for native car clients.
They do not replace the full library API; they normalize the content shape that
CarPlay, Android Auto, and Bluetooth-style Now Playing surfaces need.
"""

from __future__ import annotations

from urllib.parse import quote, unquote

from flask import Blueprint, jsonify, request

from shared.identity.hardening import SCOPE_LIBRARY_READ, require_scope

car_bp = Blueprint("car", __name__, url_prefix="")

MAX_CAR_ITEMS = 200


@car_bp.route("/api/car/search", methods=["GET"])
@require_scope(SCOPE_LIBRARY_READ, allow_trusted_network=True)
def search_car_items():
    query = request.args.get("q", "").strip()
    if not query or len(query) > 256:
        return jsonify(error="Invalid search query"), 400
    _, metadata = _load_metadata(_get_api())
    if not metadata:
        return jsonify(items=[], status="library_not_loaded"), 404
    terms = query.casefold().split()
    tracks = sorted(getattr(metadata, "tracks", []) or [], key=lambda t: t.added_at or "", reverse=True)
    matches = []
    for track in tracks:
        text = " ".join(str(getattr(track, field, "") or "") for field in ("title", "artist", "album")).casefold()
        if all(term in text for term in terms):
            matches.append(_track_item(track))
            if len(matches) == MAX_CAR_ITEMS:
                break
    return jsonify(items=matches, status="ok")


def _get_api():
    from shared.api import get_playback_state, get_scope_from_request
    from shared.collection.user_cores import get_library, get_track_by_id
    from shared.collection.user_cores import favourite_library_ids, get_favourites_manager

    return {
        "get_library": get_library,
        "get_track_by_id": get_track_by_id,
        "get_playback_state": get_playback_state,
        "get_scope_from_request": get_scope_from_request,
        "favourites_manager": get_favourites_manager(),
        "favourite_library_ids": favourite_library_ids,
    }


def _quote_id(value: str) -> str:
    return quote(str(value or ""), safe="")


def _collection_item(item_id: str, title: str, subtitle: str = "") -> dict:
    return {
        "id": item_id,
        "kind": "collection",
        "title": title,
        "subtitle": subtitle,
        "artist": "",
        "album": "",
        "duration_sec": None,
        "artwork_url": None,
        "stream_url": None,
        "is_browsable": True,
        "is_playable": False,
    }


def _track_dict(track) -> dict:
    if hasattr(track, "to_dict"):
        return track.to_dict()
    if isinstance(track, dict):
        return dict(track)
    return {
        "id": getattr(track, "id", ""),
        "title": getattr(track, "title", ""),
        "artist": getattr(track, "artist", ""),
        "album": getattr(track, "album", ""),
        "duration": getattr(track, "duration", None),
        "media_kind": getattr(track, "media_kind", None),
    }


def _track_item(track) -> dict:
    data = _track_dict(track)
    track_id = str(data.get("id") or "")
    title = str(data.get("title") or "Untitled")
    artist = str(data.get("artist") or "")
    album = str(data.get("album") or "")
    duration = data.get("duration_sec", data.get("duration"))
    preview = data.get("source") == "preview"
    return {
        **({"source": "preview"} if preview else {}),
        "id": data.get("item_id") or track_id,
        "kind": data.get("media_kind") or "track",
        "podcast_feed_id": data.get("podcast_feed_id"),
        "podcast_episode_guid": data.get("podcast_episode_guid"),
        "track_id": track_id,
        "item_id": data.get("item_id"),
        "title": title,
        "subtitle": " - ".join(part for part in (artist, album) if part),
        "artist": artist,
        "album": album,
        "duration_sec": int(duration) if isinstance(duration, (int, float)) else None,
        "artwork_url": f"/api/static/cover/{_quote_id(track_id)}?size=640&fit=square" if track_id else None,
        "stream_url": f"/api/preview/stream/{_quote_id(track_id)}" if preview else f"/api/static/stream/{_quote_id(track_id)}" if track_id else None,
        "is_browsable": False,
        "is_playable": bool(track_id) and not data.get("unavailable", False),
    }


def _load_metadata(api):
    lib = api["get_library"]()
    lib.refresh_if_stale()
    if not lib.metadata:
        lib.sync_library()
    return lib, lib.metadata


def _tracks_by_id(metadata) -> dict[str, object]:
    index = {str(track.id): track for track in getattr(metadata, "tracks", [])}
    for track in getattr(metadata, "tracks", []):
        if getattr(track, 'item_id', None):
            index[track.item_id] = track
    return index


def _playlist_items(metadata) -> list[dict]:
    playlists = getattr(metadata, "playlists", {}) or {}
    items = []
    for name, track_ids in playlists.items():
        count = len(track_ids or [])
        subtitle = f"{count} track" if count == 1 else f"{count} tracks"
        items.append(_collection_item(f"playlist:{_quote_id(name)}", str(name), subtitle))
    return items


def _podcast_items(metadata) -> list[dict]:
    subscriptions = getattr(metadata, "podcast_subscriptions", []) or []
    if subscriptions:
        items = []
        for sub in subscriptions:
            title = getattr(sub, "title", "") if not isinstance(sub, dict) else sub.get("title", "")
            author = getattr(sub, "author", "") if not isinstance(sub, dict) else sub.get("author", "")
            sub_id = getattr(sub, "id", "") if not isinstance(sub, dict) else sub.get("id", "")
            items.append(_collection_item(f"podcast:{_quote_id(sub_id or title)}", title or "Podcast", author or "Podcast"))
        return items
    return [
        _track_item(track)
        for track in getattr(metadata, "tracks", [])
        if getattr(track, "media_kind", None) == "podcast_episode"
    ][:MAX_CAR_ITEMS]


def _collection_page(item_id: str, items: list[dict], *, legacy_limit: int | None = None, **extra):
    """Answer one collection, paged when the client asks for pages.

    Older clients retain the unpaged response, including the cut it always had
    (`legacy_limit`), so a head unit that expects at most `MAX_CAR_ITEMS` rows
    keeps getting that. Native clients request bounded pages and so reach every
    row of a collection larger than one page.
    """
    if "page" not in request.args and "page_size" not in request.args:
        rows = items if legacy_limit is None else items[:legacy_limit]
        return jsonify({"id": item_id, **extra, "items": rows, "status": "ok"})
    try:
        page = int(request.args.get("page", "0"))
        size = int(request.args.get("page_size", str(MAX_CAR_ITEMS)))
        if page < 0 or not 1 <= size <= MAX_CAR_ITEMS:
            raise ValueError
    except ValueError:
        return jsonify({"error": "Invalid collection page"}), 400
    offset = page * size
    return jsonify({"id": item_id, **extra, "items": items[offset:offset + size],
                    "total": len(items), "page": page, "page_size": size, "status": "ok"})


def _home_items(metadata) -> list[dict]:
    playlists = getattr(metadata, "playlists", {}) or {}
    tracks = getattr(metadata, "tracks", []) or []
    podcast_count = len(getattr(metadata, "podcast_subscriptions", []) or [])
    if not podcast_count:
        podcast_count = len([t for t in tracks if getattr(t, "media_kind", None) == "podcast_episode"])

    return [
        _collection_item("recently-played", "Recently Played", "Resume the latest Soundsible session"),
        _collection_item("favourites", "Favourites", "Saved tracks"),
        _collection_item("playlists", "Playlists", f"{len(playlists)} playlists"),
        _collection_item("podcasts", "Podcasts", f"{podcast_count} shows or episodes"),
        _collection_item("radio", "Radio Seeds", "Choose a track to continue from"),
        _collection_item("all-tracks", "All Tracks", f"{len(tracks)} tracks"),
    ]


@car_bp.route("/api/car/home", methods=["GET"])
@require_scope(SCOPE_LIBRARY_READ, allow_trusted_network=True)
def get_car_home():
    api = _get_api()
    _, metadata = _load_metadata(api)
    if not metadata:
        return jsonify({"items": [], "sections": [], "status": "library_not_loaded"}), 404

    items = _home_items(metadata)
    return jsonify({
        "items": items,
        "sections": [{"id": "home", "title": "Soundsible", "items": items}],
        "status": "ok",
    })


@car_bp.route("/api/car/items/<path:item_id>", methods=["GET"])
@require_scope(SCOPE_LIBRARY_READ, allow_trusted_network=True)
def get_car_items(item_id: str):
    api = _get_api()
    lib, metadata = _load_metadata(api)
    if not metadata:
        return jsonify({"items": [], "status": "library_not_loaded"}), 404

    # Newest first. Unpaged answers below are cut to `MAX_CAR_ITEMS`, and the
    # manifest is stored oldest first, so an unsorted cut showed a head unit the
    # two hundred oldest songs in the library and never the ones just added.
    tracks = sorted(
        getattr(metadata, "tracks", []) or [],
        key=lambda track: track.added_at or "",
        reverse=True,
    )
    by_id = _tracks_by_id(metadata)
    collection = None
    if getattr(lib, 'db', None) is not None:
        from shared.collection.items import Collection
        collection = Collection(lib.db).snapshot()
        by_id.update({track['item_id']: track for track in collection['items']})
    item_id = str(item_id or "")

    if item_id == "all-tracks":
        if collection is not None:
            songs = [track for track in collection['items'] if track.get('in_library', True)]
            return _collection_page(item_id, [_track_item(track) for track in songs], legacy_limit=MAX_CAR_ITEMS)
        return _collection_page(item_id, [_track_item(t) for t in tracks], legacy_limit=MAX_CAR_ITEMS)

    if item_id == "playlists":
        return _collection_page(item_id, _playlist_items(metadata))

    if item_id.startswith("playlist:"):
        name = unquote(item_id.split(":", 1)[1])
        playlist_ids = (getattr(metadata, "playlists", {}) or {}).get(name)
        if playlist_ids is None:
            return jsonify({"error": "Playlist not found"}), 404
        items = [_track_item(by_id[tid]) for tid in playlist_ids if tid in by_id]
        return _collection_page(item_id, items, legacy_limit=MAX_CAR_ITEMS, title=name)

    if item_id == "favourites":
        if collection is not None:
            marked = [entry['item_id'] for entry in collection['saved'] if entry.get('favourite')]
            return _collection_page(item_id, [_track_item(by_id[value]) for value in marked if value in by_id],
                                    legacy_limit=MAX_CAR_ITEMS)
        # Only the ones we actually hold a file for — a head unit cannot stream
        # a preview.
        favourite_ids = api["favourite_library_ids"]()
        items = [_track_item(by_id[tid]) for tid in favourite_ids if tid in by_id]
        return _collection_page(item_id, items, legacy_limit=MAX_CAR_ITEMS)

    if item_id == "recently-played":
        scope = api["get_scope_from_request"]()
        state = api["get_playback_state"](scope) or {}
        track = state.get("track")
        if not track and state.get("track_id") in by_id:
            track = by_id[state["track_id"]]
        items = [_track_item(track)] if track else []
        return jsonify({"id": item_id, "items": items, "playback_state": state, "status": "ok"})

    if item_id == "podcasts":
        return _collection_page(item_id, _podcast_items(metadata))

    if item_id.startswith("podcast:"):
        feed_id = unquote(item_id.split(":", 1)[1])
        subscriptions = getattr(metadata, "podcast_subscriptions", []) or []
        known = any(str(sub.get("id") or sub.get("title") or "") == feed_id if isinstance(sub, dict)
                    else str(getattr(sub, "id", "") or getattr(sub, "title", "")) == feed_id
                    for sub in subscriptions)
        if not known:
            return jsonify({"error": "Podcast not found"}), 404
        # Only acquired episodes in this account can become native sources.
        episodes = [t for t in tracks if getattr(t, "media_kind", None) == "podcast_episode"
                    and str(getattr(t, "podcast_feed_id", "") or "") == feed_id]
        return _collection_page(item_id, [_track_item(t) for t in episodes], legacy_limit=MAX_CAR_ITEMS)

    if item_id == "radio":
        # Radio offers acquired musical items, not every file variant of one
        # item. Its chosen source is the same one used by the collection tree.
        music = ([t for t in collection['items'] if t.get('media_kind') != 'podcast_episode'
                  and t.get('source') != 'preview'] if collection is not None else
                 [t for t in tracks if getattr(t, "media_kind", None) != "podcast_episode"])
        seed_items = [_track_item(t) for t in music]
        for item in seed_items:
            item["kind"] = "radio_seed"
            item["radio_seed_track_id"] = item.get("track_id")
        return _collection_page(item_id, seed_items, legacy_limit=MAX_CAR_ITEMS)

    return jsonify({"error": "Car item not found"}), 404
