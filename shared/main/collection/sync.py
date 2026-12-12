"""The account's collection as one document: what the sync channel answers.

The collection (`shared/collection/items.py`) holds the items, the files, the saved
songs and the playlists; the library state holds the settings and the followed
shows; `saved_entities` holds the artist and album bookmarks. This module puts
them in one snapshot, annotated with loudness and artwork, and gives it a
cursor that changes whenever any part of it does
(docs/internal/platform/CONTRACT.md#sync).

`collection_payload` is the shape contract v0 answers (`/api/library/collection`
and every playlist edit); `document` is contract v1's `sync.SyncDocument`, the
same snapshot with a Ref on everything a client opens or plays.
"""

from __future__ import annotations

import logging
from hashlib import sha256
from typing import Any, Optional

from shared.collection.library_catalog import PROJECTION_VERSION
from shared.collection.refs import file_ref, item_ref
from shared.media.media_paths import remote_artwork
from shared.refs import Ref

logger = logging.getLogger(__name__)

# Invalidate persisted cursors when the Sync document gains a projection.
_SYNC_PROJECTION_REVISION = 3


def annotation_revisions(artwork) -> tuple:
    """What the annotations added to every song depend on: the artwork and loudness stores."""
    from shared.media.loudness import LoudnessStore

    return artwork.public_revision(), LoudnessStore().public_revision()


def _bookmarks_stamp() -> Optional[tuple[int, int]]:
    from shared.identity.user_context import user_config_dir

    try:
        stat = (user_config_dir() / "saved_entities.json").stat()
    except OSError:
        return None
    return stat.st_mtime_ns, stat.st_size


def cursor(lib) -> str:
    """Names this account's collection as it is now; any change to the document changes it.

    Taken before the document is built: a change that lands while it is built
    makes the next request answer in full again, never a 304 for a newer state.
    Only reads, and takes no lock, so the events that announce a change can
    carry it (`shared/presence/realtime.py`).
    """
    from shared.media.artwork import artwork_store
    from shared.collection.items import Collection
    from shared.identity.user_context import require_user_id

    state = (require_user_id(), Collection(lib.db).revisions(), annotation_revisions(artwork_store()),
             _bookmarks_stamp(), _SYNC_PROJECTION_REVISION, PROJECTION_VERSION)
    return sha256(repr(state).encode()).hexdigest()


def collection_payload(lib, *, include_catalog: bool = False) -> dict[str, Any]:
    """The collection snapshot, its songs annotated (contract v0's shape)."""
    from shared.media.artwork import artwork_store
    from shared.collection.items import Collection
    from shared.media.loudness import annotate_tracks

    payload = Collection(lib.db).snapshot(include_catalog=include_catalog)
    rows = [*payload["files"], *(row for row in payload["items"] if row.get("source") == "preview")]
    annotate_tracks(rows)
    artwork_store().annotate(rows)
    return payload


def _ref(kind: str, ident: object) -> Optional[str]:
    try:
        return str(Ref(kind, str(ident)))
    except ValueError:
        return None


def _bookmark_ref(entry: dict) -> Optional[str]:
    """The Page a bookmark opens: the catalog's artist or album, or the library's own."""
    from shared.main.refs import catalog_album_ref, catalog_artist_ref

    kind = entry["kind"]
    ids = dict(key.split(":", 2)[1:] for key in entry.get("keys") or () if key.count(":") >= 2)
    if "library" in ids:
        return _ref(kind, ids["library"])
    provider = ids.get("deezer")
    if kind == "artist":
        return str(catalog_artist_ref(entry["name"], provider))
    return str(catalog_album_ref(entry["name"], entry.get("artist") or "", provider))


def _bookmarks() -> list[dict]:
    from shared.main.collection import saved_entities

    entries = []
    for entry in saved_entities.get_entries():
        try:
            ref = _bookmark_ref(entry)
        except ValueError:
            # Bookmarked names accepted by earlier engines can exceed the path budget.
            ref = None
        entries.append({**entry, "ref": ref})
    return entries


def _shows(subscriptions: list) -> list[dict]:
    from shared.main.refs import show_ref

    shows = []
    for sub in subscriptions:
        if not isinstance(sub, dict) or not sub.get("rss_url") or not sub.get("id"):
            continue
        try:
            ref = str(show_ref(sub["rss_url"]))
        except ValueError:
            ref = None
        shows.append({"ref": ref, "id": sub["id"], "title": sub.get("title") or "",
                      "author": sub.get("author"), "rss_url": sub["rss_url"], "image_url": sub.get("image_url"),
                      "itunes_collection_id": sub.get("itunes_collection_id")})
    return shows


def document(lib, cursor_value: str) -> dict[str, Any]:
    """The collection as contract v1 sends it (`sync.SyncDocument`)."""
    from shared.collection.models import PLAYLIST_IDS, ordered_playlist_names

    payload = collection_payload(lib, include_catalog=True)
    settings = payload["settings"] or {}
    playlist_ids = settings.get(PLAYLIST_IDS) or {}
    refs = {row["item_id"]: item_ref(row["item_id"]) for row in payload["items"]}
    playlists = []
    for name in ordered_playlist_names(payload["playlists"], settings):
        items = payload["playlists"][name]
        ref = _ref("playlist", playlist_ids.get(name, ""))
        if ref is None:
            # Every playlist has an id (`LibraryMetadata` keeps the invariant);
            # one without is a library this engine has not upgraded yet.
            logger.warning("Sync: playlist %r has no id", name)
            continue
        members = [refs.get(item_id) for item_id in items]
        playlist = {"ref": ref, "name": name, "items": [str(member) for member in members if member]}
        if None in members:
            playlist["item_ids"] = items
        playlists.append(playlist)

    def row_with_ref(row):
        ref = refs.get(row.get("item_id"))
        value = {**row, "ref": str(ref) if ref else None}
        if row.get("source") == "preview" and (artwork := remote_artwork(row.get("cover"))):
            value["artwork"] = artwork
        return value

    def file_with_ref(row):
        value = row_with_ref(row)
        if ref := file_ref(row["id"]):
            value["file_ref"] = str(ref)
        return value

    return {
        "v": 1,
        "cursor": cursor_value,
        "revision": payload["revision"],
        "library_revision": payload["library_revision"],
        "items": [row_with_ref(row) for row in payload["items"]],
        "files": [file_with_ref(row) for row in payload["files"]],
        "saved": payload["saved"],
        "playlists": playlists,
        "shows": _shows(payload["podcast_subscriptions"]),
        "saved_entities": _bookmarks(),
        "albums": payload["albums"],
        "album_genres": payload["album_genres"],
        "artists": payload["artists"],
        "settings": payload["settings"],
    }
