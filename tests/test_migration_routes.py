import hashlib
import json
import uuid
from unittest.mock import MagicMock, patch

import pytest
from flask import Flask

from shared.main.routes.migration import migration_bp
from shared.api.routes.playback import playback_bp
from shared.database import DatabaseManager, instance_db
from shared.identity.hardening import SCOPE_LIBRARY_READ, SCOPE_LIBRARY_WRITE, SCOPE_PLAYBACK_CONTROL
from shared.collection.models import LibraryMetadata, Track
from tests.conftest import TEST_USER_ID
from shared.runtime import RuntimeConfig, configure_runtime, reset_runtime
from shared.telemetry import init_telemetry, reset_telemetry, user_telemetry_dir


def _hash(token: str) -> str:
    return hashlib.sha256(token.encode("utf-8")).hexdigest()


def _make_runtime(tmp_path) -> RuntimeConfig:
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
        advanced_mode=False,
    )
    configure_runtime(runtime)
    for path in (runtime.config_dir, runtime.data_dir, runtime.cache_dir, runtime.log_dir, runtime.music_dir):
        path.mkdir(parents=True, exist_ok=True)
    return runtime


def _sample_track(suffix: str) -> Track:
    return Track(
        id=f"id-{suffix}",
        title=f"Song {suffix}",
        artist="Artist Unit",
        album="Album Unit",
        duration=120,
        file_hash=f"hash-{suffix}",
        original_filename=f"{suffix}.mp3",
        file_size=1000,
        bitrate=320,
        format="mp3",
    )


def _agent_read(db: DatabaseManager) -> str:
    token = "agent-read"
    db.create_auth_token(
        str(uuid.uuid4()),
        _hash(token),
        kind="agent",
        scopes=[SCOPE_LIBRARY_READ],
        name="read",
        device_type="test",
        user_id=TEST_USER_ID,
    )
    return token


def _agent_write(db: DatabaseManager) -> str:
    token = "agent-write"
    db.create_auth_token(
        str(uuid.uuid4()),
        _hash(token),
        kind="agent",
        scopes=[SCOPE_LIBRARY_WRITE],
        name="write",
        device_type="test",
        user_id=TEST_USER_ID,
    )
    return token


def _agent_play(db: DatabaseManager) -> str:
    token = "agent-play"
    db.create_auth_token(
        str(uuid.uuid4()),
        _hash(token),
        kind="agent",
        scopes=[SCOPE_PLAYBACK_CONTROL],
        name="play",
        device_type="test",
        user_id=TEST_USER_ID,
    )
    return token


@pytest.fixture(autouse=True)
def _reset():
    reset_runtime()
    reset_telemetry()
    yield
    reset_telemetry()
    reset_runtime()


def test_migration_preview_requires_auth(tmp_path):
    _make_runtime(tmp_path)
    app = Flask(__name__)
    app.register_blueprint(migration_bp)
    client = app.test_client()
    res = client.post("/api/migration/preview", json={"format": "spotify_json", "text": "{}"})
    assert res.status_code == 403


def test_migration_preview_happy_path(tmp_path):
    runtime = _make_runtime(tmp_path)
    init_telemetry(runtime)
    app = Flask(__name__)
    app.register_blueprint(migration_bp)
    client = app.test_client()
    db = instance_db()
    read_tok = _agent_read(db)

    a = _sample_track("a")
    meta = LibraryMetadata(version=1, tracks=[a], playlists={}, settings={})
    mock_lib = MagicMock()
    mock_lib.metadata = meta
    mock_lib.refresh_if_stale = MagicMock()

    export = {
        "tracks": {
            "items": [
                {
                    "track": {
                        "name": a.title,
                        "artists": [{"name": a.artist}],
                        "album": {"name": a.album},
                    }
                }
            ]
        }
    }

    with patch("shared.main.routes.migration._loaded_library", return_value=mock_lib):
        res = client.post(
            "/api/migration/preview",
            json={"format": "spotify_json", "text": json.dumps(export)},
            headers={"Authorization": f"Bearer {read_tok}"},
        )
    assert res.status_code == 200
    body = res.get_json()
    assert body["stats"]["total"] == 1
    assert body["stats"]["matched"] == 1
    assert body["matches"][0]["matched_track_id"] == a.id


def test_migration_import_playlist_writes_metadata(tmp_path):
    _make_runtime(tmp_path)
    app = Flask(__name__)
    app.register_blueprint(migration_bp)
    client = app.test_client()
    db = instance_db()
    write_tok = _agent_write(db)

    a = _sample_track("a")
    b = _sample_track("b")
    meta = LibraryMetadata(version=1, tracks=[a, b], playlists={}, settings={})
    mock_lib = MagicMock()
    mock_lib.metadata = meta
    mock_lib.refresh_if_stale = MagicMock()

    with patch("shared.main.routes.migration._loaded_library", return_value=mock_lib):
        with patch("shared.presence.realtime.socketio") as sio:
            res = client.post(
                "/api/migration/import-playlist",
                json={"playlist_name": "Imported", "track_ids": [a.id, b.id]},
                headers={"Authorization": f"Bearer {write_tok}"},
            )
    assert res.status_code == 200
    assert "Imported" not in meta.playlists
    assert res.get_json()["playlists"]["Imported"] == [a.id, b.id]
    mock_lib.require_saved.assert_called_once()
    assert mock_lib.require_saved.call_args.kwargs["metadata"].playlists["Imported"] == [a.id, b.id]
    sio.emit.assert_called_once()


def test_migration_import_playlist_logs_batch_id(tmp_path):
    runtime = _make_runtime(tmp_path)
    init_telemetry(runtime)
    app = Flask(__name__)
    app.register_blueprint(migration_bp)
    client = app.test_client()
    db = instance_db()
    write_tok = _agent_write(db)

    a = _sample_track("a")
    meta = LibraryMetadata(version=1, tracks=[a], playlists={}, settings={})
    mock_lib = MagicMock()
    mock_lib.metadata = meta
    mock_lib.refresh_if_stale = MagicMock()

    bid = "batch-test-uuid"

    with patch("shared.main.routes.migration._loaded_library", return_value=mock_lib):
        with patch("shared.presence.realtime.socketio"):
            res = client.post(
                "/api/migration/import-playlist",
                json={"playlist_name": "Imported", "track_ids": [a.id], "batch_id": bid},
                headers={"Authorization": f"Bearer {write_tok}"},
            )
    assert res.status_code == 200

    log = (runtime.data_dir / "telemetry" / "migration-events.jsonl").read_text(encoding="utf-8").strip()
    last = json.loads(log.splitlines()[-1])
    assert last["event"] == "migration_import_apply"
    assert last["batch_id"] == bid


def test_migration_row_decision_logs(tmp_path):
    runtime = _make_runtime(tmp_path)
    init_telemetry(runtime)
    app = Flask(__name__)
    app.register_blueprint(migration_bp)
    client = app.test_client()
    db = instance_db()
    write_tok = _agent_write(db)

    res = client.post(
        "/api/migration/row-decision",
        json={"batch_id": "b-1", "source_index": 3, "decision": "confirm", "track_id": "tid"},
        headers={"Authorization": f"Bearer {write_tok}"},
    )
    assert res.status_code == 200

    log = (runtime.data_dir / "telemetry" / "migration-events.jsonl").read_text(encoding="utf-8").strip()
    row = json.loads(log.splitlines()[-1])
    assert row["event"] == "migration_row_decision"
    assert row["batch_id"] == "b-1"
    assert row["source_index"] == 3
    assert row["track_id"] == "tid"


def test_play_timing_endpoint_writes_jsonl(tmp_path, monkeypatch):
    monkeypatch.delenv("SOUNDSIBLE_TELEMETRY_ENABLED", raising=False)
    runtime = _make_runtime(tmp_path)
    init_telemetry(runtime)
    app = Flask(__name__)
    app.register_blueprint(playback_bp)
    client = app.test_client()
    db = instance_db()
    play_tok = _agent_play(db)

    res = client.post(
        "/api/playback/play-timing",
        json={
            "track_id": "tid",
            "device_id": "dev",
            "phase": "first_audio",
            "segments": {"user_click_to_audio_ms": 120},
        },
        headers={"Authorization": f"Bearer {play_tok}"},
    )
    assert res.status_code == 200
    log = (user_telemetry_dir() / "play-timing.jsonl").read_text(encoding="utf-8").strip()
    row = json.loads(log.splitlines()[-1])
    assert row["event"] == "play_timing"
    assert row["segments"]["user_click_to_audio_ms"] == 120


def test_play_timing_v2_bounds_samples_and_keeps_attempt_dimensions(tmp_path, monkeypatch):
    monkeypatch.delenv("SOUNDSIBLE_TELEMETRY_ENABLED", raising=False)
    runtime = _make_runtime(tmp_path)
    init_telemetry(runtime)
    app = Flask(__name__)
    app.register_blueprint(playback_bp)
    client = app.test_client()
    play_tok = _agent_play(instance_db())

    res = client.post(
        "/api/playback/play-timing",
        json={
            "v": 2,
            "attempt_id": "attempt-1",
            "track_id": "tid",
            "phase": "ui_click_to_playing",
            "source_kind": "preview",
            "cache_state": "url_warm",
            "egress": "relay",
            "terminal_state": "playing",
            "segments": {
                "click_to_playing_ms": 750,
                "impossible_ms": 2_711_035,
                "recovery_count": 1,
            },
        },
        headers={"Authorization": f"Bearer {play_tok}"},
    )
    assert res.status_code == 200
    row = json.loads(
        (user_telemetry_dir() / "play-timing.jsonl").read_text(encoding="utf-8").strip().splitlines()[-1]
    )
    assert row["v"] == 2
    assert row["attempt_id"] == "attempt-1"
    assert row["egress"] == "relay"
    assert row["segments"]["click_to_playing_ms"] == 750
    assert "impossible_ms" not in row["segments"]


def test_play_timing_keeps_audio_context_dimensions(tmp_path, monkeypatch):
    """A silent player is only diagnosable with the audio session's own state.

    Whether the context was running and whether the app was an installed PWA or
    a browser tab are the two facts that separate "the mixing graph stopped
    sounding" from "the stream never arrived", and neither fits in `segments`,
    which only carries numbers.
    """
    monkeypatch.delenv("SOUNDSIBLE_TELEMETRY_ENABLED", raising=False)
    runtime = _make_runtime(tmp_path)
    init_telemetry(runtime)
    app = Flask(__name__)
    app.register_blueprint(playback_bp)
    client = app.test_client()
    play_tok = _agent_play(instance_db())

    res = client.post(
        "/api/playback/play-timing",
        json={
            "v": 2,
            "phase": "ui_graph_state",
            "failure_reason": "silent_output",
            "context_state": "interrupted",
            "display_mode": "standalone",
            "transport_action": "inactive_deck_play",
            "transport_origin": "media_session",
            "mix_phase": "idle",
            "output_mode": "carrier",
            "output_event": "carrier_playing",
            "media_session_state": "playing",
            "sync_reason": "output_change",
            "segments": {"position_sec": 96, "resumed": True},
        },
        headers={"Authorization": f"Bearer {play_tok}"},
    )
    assert res.status_code == 200
    row = json.loads(
        (user_telemetry_dir() / "play-timing.jsonl").read_text(encoding="utf-8").strip().splitlines()[-1]
    )
    assert row["phase"] == "ui_graph_state"
    assert row["context_state"] == "interrupted"
    assert row["display_mode"] == "standalone"
    assert row["transport_action"] == "inactive_deck_play"
    assert row["transport_origin"] == "media_session"
    assert row["mix_phase"] == "idle"
    assert row["output_mode"] == "carrier"
    assert row["output_event"] == "carrier_playing"
    assert row["media_session_state"] == "playing"
    assert row["sync_reason"] == "output_change"
    # Seconds, not milliseconds: an `_ms` key over five minutes is dropped, and
    # a podcast duration passes that comfortably.
    assert row["segments"] == {"position_sec": 96, "resumed": True}
