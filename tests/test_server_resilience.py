"""Tests for server resilience, error handling, smoothness, and self-healing."""

from __future__ import annotations

import errno
import json
import logging
import socket
import sqlite3
import threading
import time
from pathlib import Path
from types import SimpleNamespace

import pytest
from flask import Flask

import shared.api as api
from shared import work
from shared.acquisition import download_pump
from shared.acquisition.download_queue import DownloadQueueManager, MAX_AUTO_RETRIES
from shared.api.errors import register_error_handlers
from shared.database import (
    SQLiteFile,
    quarantine_corrupt_sqlite,
    quick_check_sqlite,
    run_with_busy_retry,
)
from shared.main.live.relay_server import RelayHandler, RelayTCPServer
from shared.media.artwork_variants import VariantCache
from shared.media.loudness import store as loudness_store
from shared.presence import playback_state, realtime
from shared.url_utils import safe_http_get


def test_wsgi_disconnect_wrapper_always_closes_iterable():
    class TrackedIterable:
        def __init__(self, items, fail_after=None):
            self.items = list(items)
            self.fail_after = fail_after
            self.closed = 0

        def __iter__(self):
            for idx, item in enumerate(self.items):
                if self.fail_after is not None and idx == self.fail_after:
                    raise BrokenPipeError("peer reset")
                yield item

        def close(self):
            self.closed += 1

    log = logging.getLogger("test.wsgi")

    normal = TrackedIterable([b"a", b"b"])
    assert list(api._wrap_iterable_suppress_client_disconnect(normal, log)) == [b"a", b"b"]
    assert normal.closed == 1

    disconnected = TrackedIterable([b"a", b"b"], fail_after=1)
    assert list(api._wrap_iterable_suppress_client_disconnect(disconnected, log)) == [b"a"]
    assert disconnected.closed == 1

    early = TrackedIterable([b"a", b"b", b"c"])
    gen = api._wrap_iterable_suppress_client_disconnect(early, log)
    assert next(gen) == b"a"
    gen.close()
    assert early.closed == 1


def test_api_error_handlers_map_infrastructure_errors_to_503():
    application = Flask(__name__)
    register_error_handlers(application)

    @application.route("/pool")
    def pool_exhausted():
        raise TimeoutError("Database connection pool exhausted (16 in use)")

    @application.route("/busy")
    def db_busy():
        raise sqlite3.OperationalError("database is locked")

    @application.route("/nospc")
    def disk_full():
        raise OSError(errno.ENOSPC, "No space left on device")

    @application.route("/emfile")
    def fd_exhausted():
        raise OSError(errno.EMFILE, "Too many open files")

    client = application.test_client()

    for path, expected_code in (
        ("/pool", "db_pool_exhausted"),
        ("/busy", "database_busy"),
        ("/nospc", "disk_full"),
        ("/emfile", "resource_exhausted"),
    ):
        resp = client.get(path)
        assert resp.status_code == 503
        assert resp.get_json()["code"] == expected_code
        assert int(resp.headers["Retry-After"]) >= 1


def test_realtime_emits_swallow_transport_errors(monkeypatch):
    def boom(*_args, **_kwargs):
        raise RuntimeError("socket transport broken")

    monkeypatch.setattr(realtime.socketio, "emit", boom)

    realtime.emit_device_updated("u1", {"device_id": "d1"})
    realtime.emit_device_state("u1", "d1", {"track_id": "t1"})
    realtime.emit_to_user("custom_event", {"ok": True}, user_id="u1")


def test_recheck_sockets_isolates_per_sid_errors(monkeypatch):
    original = dict(api._admitted_sockets)
    api._admitted_sockets.clear()
    api._admitted_sockets.update({"sid-bad": "u1", "sid-expired": "u2"})
    disconnected = []

    class FakeServer:
        def get_environ(self, sid):
            if sid == "sid-bad":
                raise RuntimeError("corrupt session")
            return {
                "REQUEST_METHOD": "GET",
                "PATH_INFO": "/socket.io/",
                "SERVER_NAME": "127.0.0.1",
                "SERVER_PORT": "5005",
                "wsgi.url_scheme": "http",
            }

        def disconnect(self, sid):
            disconnected.append(sid)

    monkeypatch.setattr(realtime.socketio, "server", FakeServer())
    monkeypatch.setattr(api, "_socket_admission", lambda: (False, None))

    try:
        dropped = api.recheck_sockets()
        assert dropped == 1
        assert disconnected == ["sid-expired"]
        assert "sid-expired" not in api._admitted_sockets
    finally:
        api._admitted_sockets.clear()
        api._admitted_sockets.update(original)


def test_socket_disconnect_accepts_reason_argument_with_default_error_handler(monkeypatch):
    """python-socketio passes a disconnect reason string; on_error_default must not swallow it."""
    unregistered = []
    errors = []
    original = dict(api._admitted_sockets)
    api._admitted_sockets["sid-disc"] = "u1"

    class FakeServer:
        def get_environ(self, _sid, namespace="/"):
            return {
                "REQUEST_METHOD": "GET",
                "PATH_INFO": "/socket.io/",
                "SERVER_NAME": "127.0.0.1",
                "SERVER_PORT": "5005",
                "wsgi.url_scheme": "http",
                "flask.app": api.app,
            }

    monkeypatch.setattr(realtime.socketio, "server", FakeServer())
    monkeypatch.setattr(api, "unregister_socket", lambda sid: unregistered.append(sid) or None)
    monkeypatch.setattr(realtime.socketio, "default_exception_handler", lambda exc: errors.append(exc))
    try:
        realtime.socketio._handle_event(api.on_socket_disconnect, "disconnect", "/", "sid-disc", "transport close")
        assert errors == []
        assert unregistered == ["sid-disc"]
        assert "sid-disc" not in api._admitted_sockets
    finally:
        api._admitted_sockets.clear()
        api._admitted_sockets.update(original)


def test_config_update_fails_closed_on_corrupt_existing_config(isolated_runtime, monkeypatch):
    config_path = isolated_runtime.config_dir / "config.json"
    config_path.write_text("{corrupt json", encoding="utf-8")
    monkeypatch.setattr("shared.identity.hardening.request_is_admin_user", lambda: True)
    monkeypatch.setattr("shared.identity.hardening.get_request_auth_context", lambda **_k: {
        "kind": "owner",
        "scopes": {"admin:instance"},
        "user_id": "admin",
    })

    resp = api.app.test_client().post("/api/config", json={"quality_preference": "low"})

    assert resp.status_code == 500
    assert resp.get_json()["code"] == "config_read_failed"
    assert config_path.read_text(encoding="utf-8") == "{corrupt json"


def test_relay_times_out_stalled_headers_and_enforces_connection_cap():
    server = RelayTCPServer(
        ("127.0.0.1", 0),
        RelayHandler,
        allowed_clients=["127.0.0.1"],
        max_connections=1,
        header_timeout=0.25,
    )
    thread = threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.05}, daemon=True)
    thread.start()
    port = server.server_address[1]
    try:
        stalled = socket.create_connection(("127.0.0.1", port), timeout=2)
        try:
            deadline = time.monotonic() + 2
            while server.state.snapshot()["active_connections"] < 1 and time.monotonic() < deadline:
                time.sleep(0.01)

            overflow = socket.create_connection(("127.0.0.1", port), timeout=2)
            try:
                overflow.settimeout(2)
                reply = overflow.recv(1024)
                assert b"503 Service Unavailable" in reply
            finally:
                overflow.close()

            deadline = time.monotonic() + 2
            while server.state.snapshot()["active_connections"] > 0 and time.monotonic() < deadline:
                time.sleep(0.02)
            assert server.state.snapshot()["active_connections"] == 0
            assert server.state.snapshot()["rejected_connections"] >= 1
        finally:
            stalled.close()
    finally:
        server.shutdown()
        server.server_close()
        thread.join(timeout=2)


def test_safe_http_get_rejects_redirect_to_loopback():
    closed = []

    class FakeResp:
        def __init__(self, status_code, headers):
            self.status_code = status_code
            self.headers = headers

        def close(self):
            closed.append(self.status_code)

    calls = []

    def fake_get(url, **_kwargs):
        calls.append(url)
        if url == "https://public.example/ep.mp3":
            return FakeResp(302, {"Location": "http://127.0.0.1/secret"})
        return FakeResp(200, {})

    with pytest.raises(ValueError, match="Host not allowed"):
        safe_http_get("https://public.example/ep.mp3", getter=fake_get)

    assert calls == ["https://public.example/ep.mp3"]
    assert closed == [302]


def test_work_owner_close_and_expire_survive_callback_errors(isolated_runtime):
    ran = []
    demand = work.owner("client-1", 1)

    def bad_cb():
        raise RuntimeError("boom")

    def good_cb():
        ran.append("ok")

    demand.callbacks.add(bad_cb)
    demand.callbacks.add(good_cb)
    demand.expires = time.monotonic() - 1

    work.expire()

    assert ran == ["ok"]
    assert demand.closed


def test_watcher_is_alive_and_cancel_handles_callback_errors(tmp_path):
    from setup_tool.watcher import LibraryWatcher, MusicFolderHandler

    called = threading.Event()

    def bad_scan(_path):
        called.set()
        raise RuntimeError("transient scan failure")

    handler = MusicFolderHandler(bad_scan)
    handler.debounce_delay = 0.02
    handler._trigger_scan(tmp_path)
    assert called.wait(timeout=1.0)

    handler.debounce_delay = 5.0
    handler._trigger_scan(tmp_path)
    handler.cancel()
    assert handler.debounce_timer is None

    cfg = SimpleNamespace(watch_folders=[str(tmp_path)])
    watcher = LibraryWatcher(cfg, scan_callback=lambda _p: None)
    assert not watcher.is_alive()
    watcher.start()
    try:
        assert watcher.is_alive()
    finally:
        watcher.stop()
    assert not watcher.is_alive()


def test_download_queue_auto_retry_transient_and_respects_backoff(tmp_path):
    mgr = DownloadQueueManager(storage_path=tmp_path / "download_queue.json", socketio=None)
    item = mgr.add({"song_str": "https://www.youtube.com/watch?v=abcdefghijk"})

    for expected_retry in range(1, MAX_AUTO_RETRIES + 1):
        claimed = mgr.claim(item["id"])
        assert claimed is not None
        retried = mgr.schedule_retry(
            item["id"],
            "ERROR: Got error: 100 bytes read, 1000 more expected.",
            attempt=claimed["attempt"],
            now=1000.0,
        )
        assert retried is not None
        assert retried["status"] == "pending"
        assert retried["retry_count"] == expected_retry
        assert mgr.get_ready_pending(now=1001.0) == []
        assert len(mgr.get_ready_pending(now=retried["next_retry_at"] + 1.0)) == 1

    claimed = mgr.claim(item["id"])
    assert mgr.schedule_retry(
        item["id"],
        "ERROR: connection timed out",
        attempt=claimed["attempt"],
        now=2000.0,
    ) is None

    perm = mgr.add({"song_str": "https://www.youtube.com/watch?v=12345678901"})
    claimed_perm = mgr.claim(perm["id"])
    assert mgr.schedule_retry(
        perm["id"],
        "ERROR: This video is private",
        attempt=claimed_perm["attempt"],
        now=2000.0,
    ) is None


def test_downloader_pump_recovers_from_transient_loop_exception(monkeypatch):
    stop = threading.Event()
    calls = {"n": 0}
    submitted = []

    class FakeQueue:
        is_processing = False

        def add_log(self, _msg):
            pass

        def has_pending(self):
            calls["n"] += 1
            if calls["n"] == 1:
                raise RuntimeError("transient sqlite hiccup")
            return True

        def get_ready_pending(self):
            stop.set()
            return [{"id": "job-1"}]

    class FakeOrchestrator:
        active_jobs = {}

        def submit_task(self, task_id, _fn, *_args):
            submitted.append(task_id)

    monkeypatch.setattr(download_pump, "queue_manager_dl", FakeQueue())
    monkeypatch.setattr(download_pump, "orchestrator", FakeOrchestrator())
    monkeypatch.setattr(download_pump, "reconcile_audio_cleanup", lambda: None)
    monkeypatch.setattr(download_pump, "drain_audio_cleanup", lambda _p: None)
    monkeypatch.setattr(download_pump.user_cores, "cached_cores", lambda: [])

    download_pump.process_queue_background(stop)

    assert calls["n"] >= 2
    assert submitted == ["dl_job-1"]


def test_sqlite_busy_retry_and_bad_connection_eviction(tmp_path):
    attempts = {"n": 0}

    def flaky():
        attempts["n"] += 1
        if attempts["n"] < 3:
            raise sqlite3.OperationalError("database is locked")
        return "ok"

    assert run_with_busy_retry(flaky, attempts=4, base_delay=0.001, max_delay=0.005) == "ok"
    assert attempts["n"] == 3

    with pytest.raises(sqlite3.OperationalError, match="no such table"):
        run_with_busy_retry(lambda: (_ for _ in ()).throw(sqlite3.OperationalError("no such table: x")), attempts=3, base_delay=0.001)

    db_file = SQLiteFile(tmp_path / "test.db")
    with db_file._get_connection() as conn:
        conn.execute("CREATE TABLE t (id INTEGER PRIMARY KEY)")
    assert db_file.pool_stats()["created"] == 1
    assert db_file.pool_stats()["idle"] == 1

    with pytest.raises(sqlite3.DatabaseError):
        with db_file._get_connection():
            raise sqlite3.DatabaseError("database disk image is malformed")

    assert db_file.pool_stats()["created"] == 0
    assert db_file.pool_stats()["idle"] == 0


def test_corrupt_cache_databases_auto_quarantine_and_recover(isolated_runtime, tmp_path):
    corrupt_path = tmp_path / "broken.sqlite3"
    corrupt_path.write_bytes(b"not a valid sqlite database header at all")
    assert not quick_check_sqlite(corrupt_path)

    quarantined = quarantine_corrupt_sqlite(corrupt_path)
    assert quarantined is not None
    assert quarantined.exists()
    assert not corrupt_path.exists()

    loudness_store.reset_connections()
    lpath = loudness_store.loudness_db_path()
    lpath.parent.mkdir(parents=True, exist_ok=True)
    lpath.write_bytes(b"corrupt loudness db bytes")
    store = loudness_store.LoudnessStore()
    assert store.coverage()["measured"] == 0
    assert list(lpath.parent.glob(f"{lpath.name}.corrupt.*"))
    loudness_store.reset_connections()

    variants_root = tmp_path / "variants"
    originals_root = tmp_path / "originals"
    variants_root.mkdir()
    originals_root.mkdir()
    (variants_root / "variants.sqlite3").write_bytes(b"corrupt variants db bytes")
    vstore = VariantCache(variants_root, originals_root)
    conn = vstore._connect_index()
    try:
        assert conn.execute("SELECT bytes FROM state").fetchone()[0] == 0
    finally:
        conn.close()
    assert list(variants_root.glob("variants.sqlite3.corrupt.*"))


def test_degraded_startup_recovery_clears_reason_and_health_reports_workers(isolated_runtime, monkeypatch):
    attempts = {"n": 0}
    recovered = threading.Event()

    def flaky_core():
        attempts["n"] += 1
        if attempts["n"] < 2:
            raise RuntimeError("mount not ready")
        recovered.set()

    monkeypatch.setattr(api, "_start_core_services", flaky_core)
    api._startup_degraded_reason = "RuntimeError: mount not ready"
    api._startup_recovery_thread = None
    api._start_degraded_recovery_loop(initial_delay=0.05, max_delay=0.1)
    try:
        assert recovered.wait(timeout=2.0)
        deadline = time.monotonic() + 2.0
        while api._startup_degraded_reason is not None and time.monotonic() < deadline:
            time.sleep(0.01)
        assert api._startup_degraded_reason is None
    finally:
        api._startup_recovery_stop.set()
        if api._startup_recovery_thread:
            api._startup_recovery_thread.join(timeout=2)
        api._startup_recovery_thread = None

    monkeypatch.setattr(api, "api_observer", SimpleNamespace(is_alive=lambda: False))
    body = api.app.test_client().get("/api/health").get_json()
    assert body["watcher_active"] is False
    assert "workers" in body
    assert "storage" in body
    assert "downloader_pump" in body["workers"]
    assert "write_behind" in body["workers"]


def test_playback_state_cleanup_prunes_stale_device_maps():
    playback_state.reset_state()
    scope = "user-prune"
    old_ts = time.time() - playback_state.ACTIVE_DEVICE_TTL_SEC - 10
    playback_state._ensure_scope(scope)
    playback_state._active_devices[scope]["dev-old"] = {"last_seen_ts": old_ts}
    playback_state._registered_devices[scope]["dev-old"] = {"last_seen_ts": old_ts, "instances": {}}
    playback_state._device_revs[(scope, "dev-old")] = 5
    playback_state._instance_seqs[(scope, "dev-old")] = {"inst-1": 10}
    playback_state._last_playing_instances[(scope, "dev-old")] = "inst-1"

    playback_state._cleanup_scope(scope)

    assert (scope, "dev-old") not in playback_state._device_revs
    assert (scope, "dev-old") not in playback_state._instance_seqs
    assert (scope, "dev-old") not in playback_state._last_playing_instances
