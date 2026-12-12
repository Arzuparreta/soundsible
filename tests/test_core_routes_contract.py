"""
Minimal contract tests for core route modules that previously had zero coverage:
library, playback, and downloader.
"""

import hashlib
import uuid
from unittest.mock import MagicMock

from flask import Flask

from shared.main.routes.library import library_bp
from shared.api.routes.playback import playback_bp
from shared.api.routes.downloader import downloader_bp
from shared.database import DatabaseManager, instance_db
from shared.identity.hardening import ALL_SCOPES
from shared.collection.models import LibraryMetadata, Track
from tests.conftest import TEST_USER_ID
from shared.runtime import RuntimeConfig, configure_runtime, reset_runtime


def _track(track_id: str, title: str, *, artist: str = "Artist", album: str = "Album") -> Track:
    return Track(
        id=track_id,
        title=title,
        artist=artist,
        album=album,
        duration=180,
        file_hash=f"hash-{track_id}",
        original_filename=f"{track_id}.mp3",
        file_size=1000,
        bitrate=320,
        format="mp3",
    )


class _FakeLibrary:
    def __init__(self, metadata):
        self.metadata = metadata

    def refresh_if_stale(self):
        return None

    def sync_library(self):
        return True


def _make_runtime(tmp_path):
    runtime = RuntimeConfig(
        host="127.0.0.1",
        port=5005,
        config_dir=(tmp_path / "cfg").resolve(),
        data_dir=(tmp_path / "data").resolve(),
        cache_dir=(tmp_path / "cache").resolve(),
        log_dir=(tmp_path / "logs").resolve(),
        music_dir=(tmp_path / "music").resolve(),
        ui_dist=None,
        owner_token_file=None,
        lan_enabled=False,
        advanced_mode=True,
    )
    configure_runtime(runtime)
    for path in (runtime.config_dir, runtime.data_dir, runtime.cache_dir, runtime.log_dir):
        path.mkdir(parents=True, exist_ok=True)


def _owner_token(db: DatabaseManager) -> str:
    token = "owner-secret"
    db.create_auth_token(
        str(uuid.uuid4()),
        hashlib.sha256(token.encode("utf-8")).hexdigest(),
        kind="owner",
        scopes=sorted(ALL_SCOPES),
        name="owner",
        device_type="desktop-shell",
        user_id=TEST_USER_ID,
    )
    return token


# ---------------------------------------------------------------------------
# Library
# ---------------------------------------------------------------------------

def _patch_library_api(monkeypatch, metadata):
    fake_lib = _FakeLibrary(metadata)

    def fake_get_track_by_id(lib, track_id):
        return {t.id: t for t in (metadata.tracks or [])}.get(track_id)

    monkeypatch.setattr("shared.main.routes.library._get_api", lambda: {
        "get_library": lambda: fake_lib,
        "get_track_by_id": fake_get_track_by_id,
        "mark_track_metadata_updated": lambda: None,
        "ensure_library_metadata": lambda lib: metadata,
        "socketio": MagicMock(),
        "get_downloader": lambda **kw: MagicMock(),
        "favourites_manager": MagicMock(),
        "favourite_library_ids": lambda: [],
        "emit_to_user": MagicMock(),
        "is_trusted_network": lambda: True,
        "LibraryMetadata": LibraryMetadata,
    })


def test_library_get_returns_metadata(tmp_path, monkeypatch):
    reset_runtime()
    _make_runtime(tmp_path)
    metadata = LibraryMetadata(
        version=1,
        tracks=[_track("t1", "One")],
        playlists={},
        settings={},
    )
    _patch_library_api(monkeypatch, metadata)

    app = Flask(__name__)
    app.register_blueprint(library_bp)
    client = app.test_client()

    resp = client.get("/api/library")
    assert resp.status_code == 200
    body = resp.get_json()
    assert body["tracks"][0]["id"] == "t1"


def test_library_sync_returns_success(tmp_path, monkeypatch):
    reset_runtime()
    _make_runtime(tmp_path)
    metadata = LibraryMetadata(version=1, tracks=[], playlists={}, settings={})
    _patch_library_api(monkeypatch, metadata)

    app = Flask(__name__)
    app.register_blueprint(library_bp)
    client = app.test_client()
    db = instance_db()
    token = _owner_token(db)

    resp = client.post(
        "/api/library/sync",
        headers={"Authorization": f"Bearer {token}"},
    )
    assert resp.status_code == 200
    assert resp.get_json()["status"] == "success"


def test_library_favourites_toggle(tmp_path, monkeypatch):
    reset_runtime()
    _make_runtime(tmp_path)
    metadata = LibraryMetadata(
        version=1,
        tracks=[_track("t1", "One")],
        playlists={},
        settings={},
    )
    fav = MagicMock()
    fav.get_all.return_value = ["t1"]
    fav.toggle.return_value = True

    client, token, _ = _favourites_client(monkeypatch, metadata, fav)

    resp = client.post(
        "/api/library/favourites/toggle",
        json={"track_id": "t1"},
        headers={"Authorization": f"Bearer {token}"},
    )
    assert resp.status_code == 200
    body = resp.get_json()
    assert "is_favourite" in body
    assert body["is_favourite"] is True
    fav.toggle.assert_called_once_with("t1")


def _favourites_client(monkeypatch, metadata, fav, library_ids=None):
    """Library blueprint wired to a stub favourites manager. Returns (client, token, emit)."""
    fake_lib = _FakeLibrary(metadata)
    emit = MagicMock()
    monkeypatch.setattr("shared.main.routes.library._get_api", lambda: {
        "get_library": lambda: fake_lib,
        "get_track_by_id": lambda lib, tid: {t.id: t for t in metadata.tracks}.get(tid),
        "socketio": MagicMock(),
        "favourites_manager": fav,
        "favourite_library_ids": lambda: list(library_ids or []),
        "emit_to_user": emit,
        "is_trusted_network": lambda: True,
    })
    # Saving goes through `shared.main.collection.saved_songs`, which reads the same two.
    monkeypatch.setattr("shared.collection.user_cores.get_favourites_manager", lambda *args, **kwargs: fav)
    monkeypatch.setattr("shared.presence.realtime.emit_to_user", emit)

    app = Flask(__name__)
    app.register_blueprint(library_bp)
    return app.test_client(), _owner_token(instance_db()), emit


def test_library_favourites_toggle_accepts_an_identity_entry(tmp_path, monkeypatch):
    """A song that is not downloaded is favourited by identity, not by library id."""
    reset_runtime()
    _make_runtime(tmp_path)
    metadata = LibraryMetadata(version=1, tracks=[], playlists={}, settings={})
    fav = MagicMock()
    fav.set_favourite.return_value = True

    client, token, emit = _favourites_client(monkeypatch, metadata, fav)

    entry = {"keys": ["yt:vid123"], "title": "Weightless", "artist": "Marconi Union", "duration": 490}
    resp = client.post(
        "/api/library/favourites/toggle",
        json={"favourite": entry},
        headers={"Authorization": f"Bearer {token}"},
    )
    assert resp.status_code == 200
    assert resp.get_json()["is_favourite"] is True
    fav.set_favourite.assert_called_once_with(entry)
    fav.toggle.assert_not_called()
    # Other devices on this account have to learn about it.
    emit.assert_called_once_with("favourites_updated")


def test_library_favourites_toggle_rejects_an_entry_without_identity(tmp_path, monkeypatch):
    reset_runtime()
    _make_runtime(tmp_path)
    metadata = LibraryMetadata(version=1, tracks=[], playlists={}, settings={})
    fav = MagicMock()
    fav.set_favourite.side_effect = ValueError("no keys")

    client, token, _ = _favourites_client(monkeypatch, metadata, fav)

    resp = client.post(
        "/api/library/favourites/toggle",
        json={"favourite": {"keys": [], "title": "Nameless"}},
        headers={"Authorization": f"Bearer {token}"},
    )
    assert resp.status_code == 400


def test_library_favourites_get_keeps_returning_library_ids(tmp_path, monkeypatch):
    """The documented contract agents and the car UI depend on."""
    reset_runtime()
    _make_runtime(tmp_path)
    metadata = LibraryMetadata(version=1, tracks=[_track("t1", "One")], playlists={}, settings={})
    fav = MagicMock()

    client, _, _ = _favourites_client(monkeypatch, metadata, fav, library_ids=["t1"])

    resp = client.get("/api/library/favourites")
    assert resp.status_code == 200
    assert resp.get_json() == ["t1"]


def test_library_favourite_entries_expose_snapshots(tmp_path, monkeypatch):
    reset_runtime()
    _make_runtime(tmp_path)
    metadata = LibraryMetadata(version=1, tracks=[], playlists={}, settings={})
    fav = MagicMock()
    fav.get_favourite_entries.return_value = [
        {"keys": ["yt:vid123"], "title": "Weightless", "artist": "Marconi Union"}
    ]

    client, _, _ = _favourites_client(monkeypatch, metadata, fav)

    resp = client.get("/api/library/favourites/entries")
    assert resp.status_code == 200
    body = resp.get_json()
    assert body["version"] == 2
    assert body["favourites"][0]["keys"] == ["yt:vid123"]
    assert body["favourites"][0]["title"] == "Weightless"


def test_library_saved_lists_the_whole_collection(tmp_path, monkeypatch):
    """What the player unions with the scanned library to draw one collection."""
    reset_runtime()
    _make_runtime(tmp_path)
    metadata = LibraryMetadata(version=1, tracks=[], playlists={}, settings={})
    fav = MagicMock()
    fav.get_entries.return_value = [
        {"keys": ["yt:vid123"], "title": "Weightless", "favourite": False}
    ]

    client, _, _ = _favourites_client(monkeypatch, metadata, fav)

    resp = client.get("/api/library/saved")
    assert resp.status_code == 200
    body = resp.get_json()
    assert body["version"] == 3
    assert body["saved"][0]["keys"] == ["yt:vid123"]
    assert body["saved"][0]["favourite"] is False


def test_library_saved_toggle_adds_by_identity(tmp_path, monkeypatch):
    """Saving is not downloading and not favouriting: it just claims the song."""
    reset_runtime()
    _make_runtime(tmp_path)
    metadata = LibraryMetadata(version=1, tracks=[], playlists={}, settings={})
    fav = MagicMock()
    fav.toggle_saved.return_value = True

    client, token, emit = _favourites_client(monkeypatch, metadata, fav)

    entry = {"keys": ["yt:vid123"], "title": "Weightless", "artist": "Marconi Union"}
    resp = client.post(
        "/api/library/saved/toggle",
        json={"entry": entry},
        headers={"Authorization": f"Bearer {token}"},
    )
    assert resp.status_code == 200
    assert resp.get_json()["is_saved"] is True
    fav.toggle_saved.assert_called_once_with(entry)
    fav.set_favourite.assert_not_called()
    emit.assert_called_once_with("favourites_updated")


def test_library_saved_toggle_rejects_a_missing_entry(tmp_path, monkeypatch):
    reset_runtime()
    _make_runtime(tmp_path)
    metadata = LibraryMetadata(version=1, tracks=[], playlists={}, settings={})
    fav = MagicMock()
    fav.toggle_saved.side_effect = ValueError("no keys")

    client, token, _ = _favourites_client(monkeypatch, metadata, fav)

    assert client.post(
        "/api/library/saved/toggle",
        json={},
        headers={"Authorization": f"Bearer {token}"},
    ).status_code == 400
    assert client.post(
        "/api/library/saved/toggle",
        json={"entry": {"keys": []}},
        headers={"Authorization": f"Bearer {token}"},
    ).status_code == 400


# ---------------------------------------------------------------------------
# Playback
# ---------------------------------------------------------------------------

def _patch_playback_api(monkeypatch, *, playback_state=None):
    fake_lib = _FakeLibrary(LibraryMetadata(version=1, tracks=[], playlists={}, settings={}))
    _devices = {}

    def fake_register_device(scope, device_id, device_name, device_type, form_factor=None):
        # The row `playback_state` answers (events.Device): the route emits it as device_updated.
        dev = {"device_id": device_id, "device_name": device_name, "device_type": device_type, "form_factor": form_factor,
               "online": False, "socket_active": False, "protocol": None, "commands": [], "playing": None}
        _devices.setdefault(scope, {})[device_id] = dev
        return dev

    def fake_list_devices(scope):
        return list(_devices.get(scope, {}).values())

    monkeypatch.setattr("shared.api.routes.playback._get_api", lambda: {
        "get_library": lambda: fake_lib,
        "get_playback_state": lambda scope: playback_state or {},
        "get_scope_from_request": lambda: "default",
        "get_track_by_id": lambda lib, tid: None,
        "socketio": MagicMock(),
        "register_device": fake_register_device,
        "list_registered_devices": fake_list_devices,
        "is_trusted_network": lambda: True,
    })


def test_devices_register_and_list(tmp_path, monkeypatch):
    reset_runtime()
    _make_runtime(tmp_path)
    _patch_playback_api(monkeypatch)

    app = Flask(__name__)
    app.register_blueprint(playback_bp)
    client = app.test_client()

    reg = client.post("/api/devices/register", json={
        "device_id": "d1",
        "device_name": "Phone",
        "device_type": "mobile",
    })
    assert reg.status_code == 200
    body = reg.get_json()
    assert body["status"] == "registered"
    assert body["device"]["device_id"] == "d1"

    lst = client.get("/api/devices")
    assert lst.status_code == 200
    devices = lst.get_json()["devices"]
    assert any(d["device_id"] == "d1" for d in devices)


# ---------------------------------------------------------------------------
# Downloader
# ---------------------------------------------------------------------------

class _FakeDownloaderWrapper:
    def __init__(self):
        self.downloader = MagicMock()
        self.downloader.search_youtube = lambda q, max_results=10, use_ytmusic=True, enrich_missing=True: [
            {"id": "yt1", "title": q, "artist": "A"}
        ]


def _patch_downloader_api(monkeypatch):
    fake_dl = _FakeDownloaderWrapper()
    fake_svc = MagicMock()
    fake_svc.queue = []
    fake_svc.is_processing = False
    fake_svc.log_buffer = []
    fake_svc.add.return_value = {"id": "dl1"}
    fake_svc.add_many.return_value = [{"id": "dl1"}]
    fake_svc.list_items.return_value = []
    fake_svc.logs_for.return_value = []
    monkeypatch.setattr("shared.api.routes.downloader._get_api", lambda: {
        "get_library": lambda: _FakeLibrary(LibraryMetadata(version=1, tracks=[], playlists={}, settings={})),
        "get_downloader": lambda **kw: fake_dl,
        "user_id": "testuser",
        "queue_manager_dl": fake_svc,
        "start_downloader_pump": lambda: None,
        "parse_intake_item": lambda item: (item, None),
        "enqueue": lambda items, user_id: ([{"index": n, "id": row["id"], "source_type": None}
                                             for n, row in enumerate(fake_svc.add_many(items, user_id=user_id))], []),
        "is_trusted_network": lambda: True,
        "downloader_service": fake_svc,
    })


def test_downloader_queue_add_and_status(tmp_path, monkeypatch):
    reset_runtime()
    _make_runtime(tmp_path)
    _patch_downloader_api(monkeypatch)

    app = Flask(__name__)
    app.register_blueprint(downloader_bp)
    client = app.test_client()
    db = instance_db()
    token = _owner_token(db)

    resp = client.post(
        "/api/downloader/queue",
        json={"items": [{"id": "dl1", "song_str": "test"}]},
        headers={"Authorization": f"Bearer {token}"},
    )
    assert resp.status_code == 200
    body = resp.get_json()
    assert "queued" in body or "status" in body

    status = client.get("/api/downloader/queue/status")
    assert status.status_code == 200
    body = status.get_json()
    assert "is_processing" in body


def test_downloader_youtube_search_contract(tmp_path, monkeypatch):
    reset_runtime()
    _make_runtime(tmp_path)
    _patch_downloader_api(monkeypatch)

    app = Flask(__name__)
    app.register_blueprint(downloader_bp)
    client = app.test_client()

    resp = client.get("/api/downloader/youtube/search?q=test")
    assert resp.status_code == 200
    body = resp.get_json()
    assert "results" in body
    assert isinstance(body["results"], list)
    if body["results"]:
        assert "id" in body["results"][0]


def test_explicit_favourite_intention_and_invalid_payloads(tmp_path, monkeypatch):
    reset_runtime()
    _make_runtime(tmp_path)
    metadata = LibraryMetadata(version=1, tracks=[_track("t1", "One")], playlists={}, settings={})
    manager = MagicMock()
    manager.set_favourite.return_value = False
    client, token, emit = _favourites_client(monkeypatch, metadata, manager)
    headers = {"Authorization": f"Bearer {token}"}
    entry = {"keys": ["lib:t1"], "title": "One", "artist": "Artist"}
    response = client.put("/api/library/favourites", json={"entry": entry, "marked": False}, headers=headers)
    assert response.status_code == 200
    assert response.get_json()["is_favourite"] is False
    manager.set_favourite.assert_called_once_with(entry, favourite=False, save_if_missing=False)
    emit.assert_called_with("favourites_updated")
    for payload in ([entry], {"entry": entry, "marked": "false"}, {"entry": entry}):
        assert client.put("/api/library/favourites", json=payload, headers=headers).status_code == 400


def test_v1_track_metadata_uses_exact_file_and_existing_operations(tmp_path, monkeypatch):
    from io import BytesIO

    from PIL import Image

    from scripts.api_contract import validate_response
    from shared.collection.refs import file_ref
    from shared.media.artwork import artwork_store

    reset_runtime()
    _make_runtime(tmp_path)
    target = _track("legacy file", "Before")
    other = _track("other", "Other")
    podcast = _track("episode", "Episode")
    podcast.media_kind = "podcast_episode"
    metadata = LibraryMetadata(version=1, tracks=[target, other, podcast], playlists={}, settings={})
    _patch_library_api(monkeypatch, metadata)
    from shared.main.routes import library as routes

    api = routes._get_api()
    update = MagicMock(return_value=True)
    api["mark_track_metadata_updated"] = update
    monkeypatch.setattr(routes, "_get_api", lambda: api)
    app = Flask(__name__)
    app.register_blueprint(library_bp)
    client = app.test_client()
    db = instance_db()
    owner = {"Authorization": f"Bearer {_owner_token(db)}"}
    db.create_auth_token(
        str(uuid.uuid4()), hashlib.sha256(b"read-token").hexdigest(),
        kind="device", scopes=["library:read"], name="Reader", device_type="ios", user_id=TEST_USER_ID,
    )
    ref = str(file_ref(target.id))
    base = f"/api/v1/library/files/{ref}"
    fields = {"title": "After", "artist": "New artist", "album": "New album", "album_artist": None}
    assert client.post(f"{base}/metadata", json=fields, headers={"Authorization": "Bearer read-token"}).status_code == 403
    assert client.post("/api/v1/library/files/item:other/metadata", json=fields, headers=owner).status_code == 400
    assert client.post("/api/v1/library/files/file:episode/metadata", json=fields, headers=owner).status_code == 404
    assert client.post(f"{base}/metadata", json={"genre": "Jazz"}, headers=owner).status_code == 400
    update.assert_not_called()

    result = client.post(f"{base}/metadata", json=fields, headers=owner)
    validate_response("track_metadata.TrackMetadataResult", result.get_json())
    assert result.get_json() == {"status": "success", "ref": ref}
    update.assert_called_once_with(api["get_library"](), target.id, changes=fields)

    image = BytesIO()
    Image.new("RGB", (4, 4), "blue").save(image, format="PNG")
    image.seek(0)
    result = client.post(f"{base}/cover", data={"file": (image, "cover.png")}, headers=owner)
    assert result.get_json() == {"status": "success", "ref": ref}
    update.assert_called_with(api["get_library"](), target.id, cover_source="manual")
    assert artwork_store().effective_ref(target.id)["source"] == "manual"

    result = client.post(f"{base}/cover/none", headers=owner)
    assert result.get_json() == {"status": "success", "ref": ref}
    update.assert_called_with(api["get_library"](), target.id, cover_source="none")
    legacy = client.post("/api/library/track-labels/other/metadata", json=fields, headers=owner)
    assert legacy.get_json() == {"status": "success", "storage": "library", "id": other.id}
