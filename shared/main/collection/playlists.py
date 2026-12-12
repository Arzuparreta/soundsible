"""Editing the account's playlists.

A playlist holds collection items. A song is added either as an item the
collection already holds (its item id, or a file or video id that names one)
or as a saved-song entry (`shared/main/collection/saved_songs.py`), which the same write
admits to the collection first. The library route and the `add_to_playlist`
command (`shared/main/commands.py`) both add through here.
"""

from __future__ import annotations

from collections import Counter
from typing import Any, Optional

from shared.collection.library_lifecycle import LibraryPersistenceError, serialized
from shared.refs import Ref


class PlaylistError(Exception):
    def __init__(self, message: str, status: int = 400):
        super().__init__(message)
        self.status = status


def _load():
    from shared.collection.user_cores import ensure_library_metadata

    lib, metadata = ensure_library_metadata()
    if not metadata:
        raise PlaylistError("Library not loaded", 404)
    return lib, metadata


def _resolve_name(metadata, target: str | Ref) -> str:
    name = metadata.playlist_named_by(target.id) if isinstance(target, Ref) else target
    if name not in metadata.playlists:
        raise PlaylistError("Playlist not found", 404)
    return name


def _commit(lib, metadata):
    from shared.presence.realtime import emit_to_user

    if not lib._save_metadata(metadata=metadata):
        raise LibraryPersistenceError(getattr(lib, "last_save_error", "library_conflict"))
    emit_to_user("library_updated")
    return metadata


def _string_list(value, field: str) -> list[str]:
    if not isinstance(value, list) or not all(isinstance(item, str) for item in value):
        raise PlaylistError(f"{field} must be a string list")
    return value


def _validate_edit(current: list[str], data: dict, require_snapshot: bool) -> None:
    if not isinstance(data, dict):
        raise PlaylistError("object body required")
    if "expected_track_ids" in data:
        if _string_list(data["expected_track_ids"], "expected_track_ids") != current:
            raise PlaylistError("Playlist changed; refresh before editing", 409)
    elif require_snapshot:
        raise PlaylistError("expected_track_ids required")


@serialized
def create_playlist(data: dict):
    lib, metadata = _load()
    value = data.get("name") if isinstance(data, dict) else None
    if not isinstance(value, str) or not (name := value.strip()):
        raise PlaylistError("name is required")
    if name in metadata.playlists:
        raise PlaylistError("Playlist already exists", 409)
    metadata = metadata.copy_for_playlist_edit()
    metadata.create_playlist(name)
    return _commit(lib, metadata), metadata.playlist_id(name)


@serialized
def duplicate_playlist(target: Ref, data: dict):
    lib, metadata = _load()
    name = _resolve_name(metadata, target)
    suffix = data.get("copy_suffix")
    numbered = data.get("numbered_copy_suffix")
    if not isinstance(suffix, str) or not suffix.strip():
        raise PlaylistError("copy_suffix is required")
    if not isinstance(numbered, str) or numbered.count("{n}") != 1:
        raise PlaylistError("numbered_copy_suffix must contain one {n}")

    copy_name = (name + suffix).strip()
    number = 2
    while copy_name in metadata.playlists:
        copy_name = (name + numbered.replace("{n}", str(number))).strip()
        number += 1

    metadata = metadata.copy_for_playlist_edit()
    metadata.create_playlist(copy_name, list(metadata.playlists[name]))
    return _commit(lib, metadata), metadata.playlist_id(copy_name)


@serialized
def update_playlist(target: str | Ref, data: dict, *, require_snapshot: bool = False):
    lib, metadata = _load()
    name = _resolve_name(metadata, target)
    current = metadata.playlists[name]
    typed = isinstance(target, Ref)
    _validate_edit(current, data, require_snapshot or typed)
    if typed and not {"name", "track_ids", "cover_track_id"}.intersection(data):
        raise PlaylistError("name, track_ids or cover_track_id required")
    proposed_ids = _string_list(data.get("track_ids", current), "track_ids")
    if typed and Counter(proposed_ids) - Counter(current):
        raise PlaylistError("track_ids may only reorder or remove existing entries")
    new_name = None
    if "name" in data:
        value = data["name"]
        if not isinstance(value, str) or not (new_name := value.strip()):
            raise PlaylistError("name cannot be empty")

    cover_tid = None
    if "cover_track_id" in data:
        cover = data["cover_track_id"]
        if cover is not None and not isinstance(cover, str):
            raise PlaylistError("Invalid cover_track_id (not in playlist)")
        cover_tid = (cover or "").strip() or None
        if cover_tid is not None and cover_tid not in proposed_ids:
            raise PlaylistError("Invalid cover_track_id (not in playlist)")

    metadata = metadata.copy_for_playlist_edit()
    if new_name is not None and (new_name != name or not typed):
        if not metadata.rename_playlist(name, new_name):
            raise PlaylistError("Rename failed (new name may already exist)", 409)
        name = new_name
    if "track_ids" in data:
        metadata.set_playlist_tracks(name, proposed_ids)
    if "cover_track_id" in data:
        metadata.set_playlist_cover_track_id(name, cover_tid)
    return _commit(lib, metadata)


@serialized
def reorder_playlists(data: dict, *, require_snapshot: bool):
    lib, metadata = _load()
    if not isinstance(data, dict):
        raise PlaylistError("object body required")
    if require_snapshot and "expected_order" not in data:
        raise PlaylistError("expected_order required")
    order = data.get("order")
    if not isinstance(order, list):
        raise PlaylistError("order must be a list of playlist names")
    if "expected_order" in data:
        if _string_list(data["expected_order"], "expected_order") != metadata.ordered_playlist_names():
            raise PlaylistError("Playlist order changed; refresh before editing", 409)
        if not all(isinstance(name, str) for name in order) or len(order) != len(set(order)) or set(order) != set(metadata.playlists):
            raise PlaylistError("order must contain every playlist once")
    metadata = metadata.copy_for_playlist_edit()
    metadata.reorder_playlists(order)
    return _commit(lib, metadata)


@serialized
def delete_playlist(target: str | Ref, data: dict, *, require_snapshot: bool = False):
    lib, metadata = _load()
    name = _resolve_name(metadata, target)
    _validate_edit(metadata.playlists[name], data, require_snapshot or isinstance(target, Ref))
    metadata = metadata.copy_for_playlist_edit()
    metadata.delete_playlist(name)
    return _commit(lib, metadata)


@serialized
def add_to_playlist(target: str | Ref, *, item_id: Optional[str] = None, entry: Optional[dict[str, Any]] = None):
    """Add one song to the playlist ``target``; ``(library, item_id, metadata)`` after the write.

    ``metadata`` is the edited library when an item was added, None when an
    entry was (that write publishes the collection instead). PlaylistError
    when there is no library, no such playlist, or no identity to add.
    """
    from shared.collection.items import Collection
    from shared.collection.entries import _normalise_entry
    from shared.presence.realtime import emit_to_user

    lib, metadata = _load()
    name = _resolve_name(metadata, target)
    if entry is not None:
        normalised = _normalise_entry(entry, default_favourite=False) if isinstance(entry, dict) else None
        if normalised is None:
            raise PlaylistError("entry needs an identity")
        if not lib._save_metadata(metadata=metadata.copy_for_playlist_edit(), playlist_entry=(name, normalised)):
            raise LibraryPersistenceError(lib.last_save_error)
        emit_to_user("library_updated")
        emit_to_user("favourites_updated")
        return lib, normalised["item_id"], None
    if not isinstance(item_id, str) or not item_id:
        raise PlaylistError("track_id is required")
    item_id = Collection(lib.db).identify([f"item:{item_id}", f"lib:{item_id}", f"yt:{item_id}"]) or item_id
    metadata = metadata.copy_for_playlist_edit()
    metadata.add_to_playlist(name, item_id)
    return lib, item_id, _commit(lib, metadata)
