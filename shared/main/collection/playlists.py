"""Adding songs to the account's playlists.

A playlist holds collection items. A song is added either as an item the
collection already holds (its item id, or a file or video id that names one)
or as a saved-song entry (`shared/main/collection/saved_songs.py`), which the same write
admits to the collection first. The library route and the `add_to_playlist`
command (`shared/main/commands.py`) both add through here.
"""

from __future__ import annotations

from typing import Any, Optional

from shared.collection.library_lifecycle import LibraryPersistenceError, serialized


class PlaylistError(Exception):
    def __init__(self, message: str, status: int = 400):
        super().__init__(message)
        self.status = status


@serialized
def add_to_playlist(name: str, *, item_id: Optional[str] = None, entry: Optional[dict[str, Any]] = None):
    """Add one song to the playlist ``name``; ``(library, item_id, metadata)`` after the write.

    ``metadata`` is the edited library when an item was added, None when an
    entry was (that write publishes the collection instead). PlaylistError
    when there is no library, no such playlist, or no identity to add.
    """
    from shared.collection.items import Collection
    from shared.collection.entries import _normalise_entry
    from shared.presence.realtime import emit_to_user
    from shared.collection.user_cores import ensure_library_metadata

    lib, metadata = ensure_library_metadata()
    if not metadata:
        raise PlaylistError("Library not loaded", 404)
    if name not in metadata.playlists:
        raise PlaylistError("Playlist not found", 404)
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
    if not lib._save_metadata(metadata=metadata):
        raise LibraryPersistenceError(getattr(lib, "last_save_error", "library_conflict"))
    emit_to_user("library_updated")
    return lib, item_id, metadata
