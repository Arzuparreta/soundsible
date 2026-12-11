"""Playlists have a stable id, so a `playlist:<id>` Ref survives a rename (E6)."""

import json
import sqlite3

import pytest

from shared.api import app as api_app
from shared.database import DatabaseManager
from shared.db.schema import _SCHEMA_READY
from shared.identity.hardening import _rate_limiter
from shared.collection.models import PLAYLIST_IDS, LibraryMetadata, Track, assign_playlist_ids
from shared.identity.multiuser_migration import ensure_multiuser_layout
from shared.refs import Ref
from shared.identity.user_context import user_context
from shared.collection.user_cores import get_user_core, reset_user_cores


@pytest.fixture
def client():
    _rate_limiter._events.clear()
    reset_user_cores()
    yield api_app.test_client()
    _rate_limiter._events.clear()


def _track(track_id):
    return Track(id=track_id, title=track_id, artist="Artist", album="Album", duration=200,
                 file_hash=track_id, original_filename=f"{track_id}.m4a", file_size=10,
                 bitrate=128, format="m4a")


def _seed(playlists, settings=None):
    user_id = ensure_multiuser_layout()["user_id"]
    with user_context(user_id):
        library = get_user_core(user_id).library
        library.metadata = LibraryMetadata(version=1, tracks=[_track("a"), _track("b")],
                                           playlists=playlists, settings=settings or {})
        assert library._save_metadata() is True
    return user_id


def _ids(client):
    return client.get("/api/library").get_json()["settings"].get(PLAYLIST_IDS)


def test_the_invariant_keeps_ids_and_never_reuses_one():
    settings = {PLAYLIST_IDS: {"Kept": "k1", "Gone": "g1", "Twin": "k1", "Bad": "a/b", "Odd": 7}}
    names = ["Kept", "Twin", "Bad", "Odd", "New"]
    assert assign_playlist_ids(names, settings) is True
    ids = settings[PLAYLIST_IDS]
    assert ids["Kept"] == "k1"
    assert set(ids) == set(names)
    assert len(set(ids.values())) == len(names)
    assert assign_playlist_ids(names, settings) is False
    assert all(Ref("playlist", value) for value in ids.values())


def test_a_library_without_playlists_gets_no_id_map():
    settings = {}
    assert assign_playlist_ids([], settings) is False
    assert settings == {}


def test_renaming_a_playlist_keeps_its_ref(client):
    _seed({"Road": ["a"]})
    road = _ids(client)["Road"]

    response = client.patch("/api/library/playlists/Road", json={"name": "Night drive"})

    assert response.status_code == 200, response.get_json()
    assert response.get_json()["settings"][PLAYLIST_IDS] == {"Night drive": road}
    assert _ids(client) == {"Night drive": road}


def test_create_and_delete_keep_the_map_exact(client):
    _seed({"Road": ["a"]})
    road = _ids(client)["Road"]

    assert client.post("/api/library/playlists", json={"name": "Gym"}).status_code == 200
    ids = _ids(client)
    assert ids["Road"] == road and ids["Gym"] not in (None, road)

    assert client.delete("/api/library/playlists/Road").status_code == 200
    assert _ids(client) == {"Gym": ids["Gym"]}


def test_a_whole_library_write_without_ids_gets_them(client):
    """A client that saves the whole library and knows nothing of ids keeps the invariant."""
    user_id = _seed({"Road": ["a"]})
    road = _ids(client)["Road"]
    with user_context(user_id):
        library = get_user_core(user_id).library
        metadata = library.metadata
        metadata.playlists["Old client"] = ["b"]
        assert library._save_metadata() is True
    ids = _ids(client)
    assert ids["Road"] == road and set(ids) == {"Road", "Old client"}


def test_a_library_from_before_ids_gets_them_once_on_upgrade(tmp_path):
    db_path = tmp_path / "library.db"
    manager = DatabaseManager(db_path)
    manager.replace_library(LibraryMetadata(version=1, tracks=[_track("a")],
                                            playlists={"Road": ["a"], "Gym": []}, settings={}))
    # Rewind it to how an engine before ids left it.
    with sqlite3.connect(db_path) as conn:
        conn.execute("UPDATE library_state SET settings_json='{}' WHERE singleton=1")
        revision = conn.execute("SELECT revision FROM library_state").fetchone()[0]

    # The engine that upgrades is a new process: it has not reconciled this file yet.
    _SCHEMA_READY.pop(str(db_path), None)
    DatabaseManager(db_path)
    with sqlite3.connect(db_path) as conn:
        settings_json, upgraded = conn.execute("SELECT settings_json, revision FROM library_state").fetchone()
    ids = json.loads(settings_json)[PLAYLIST_IDS]
    assert set(ids) == {"Road", "Gym"} and upgraded == revision + 1

    metadata, _ = DatabaseManager(db_path).load_library_snapshot()
    assert metadata.settings[PLAYLIST_IDS] == ids
    assert metadata.playlist_named_by(ids["Gym"]) == "Gym"
    assert metadata.playlist_id("Road") == ids["Road"]
