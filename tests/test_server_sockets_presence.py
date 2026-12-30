"""Tests for Socket.IO resilience and presence state cleanup."""

from __future__ import annotations

import time

import shared.api as api
from shared.presence import playback_state, realtime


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


def test_socket_connect_refuses_connection_when_admission_raises(monkeypatch):
    """An admission TimeoutError must return False (refuse socket), never None via on_error_default."""
    joined = []
    original = dict(api._admitted_sockets)
    api._admitted_sockets.clear()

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

    def fail_admission():
        raise TimeoutError("Database connection pool exhausted")

    monkeypatch.setattr(realtime.socketio, "server", FakeServer())
    monkeypatch.setattr(api, "_socket_admission", fail_admission)
    monkeypatch.setattr(api, "join_room", lambda *args, **kwargs: joined.append((args, kwargs)))

    try:
        result = realtime.socketio._handle_event(api.on_socket_connect, "connect", "/", "sid-fail", {})
        assert result is False
        assert "sid-fail" not in api._admitted_sockets
        assert joined == []
    finally:
        api._admitted_sockets.clear()
        api._admitted_sockets.update(original)


def test_playback_state_cleanup_preserves_monotonic_device_revs_after_expiry(isolated_runtime, monkeypatch):
    playback_state.reset_state()
    scope = "user-prune"
    now = {"t": 1_000_000.0}
    monkeypatch.setattr(playback_state.time, "time", lambda: now["t"])

    for idx in range(40):
        res = playback_state.put_state(scope, {
            "device_id": "dev-1",
            "instance_id": "inst-1",
            "seq": idx + 1,
            "track_id": "t1",
            "is_playing": True,
        })
        assert res is not None and res["rev"] == idx + 1

    # Advance past ACTIVE_DEVICE_TTL_SEC (90s) so the offline device expires from active/registered maps.
    now["t"] += playback_state.ACTIVE_DEVICE_TTL_SEC + 110
    playback_state._ensure_scope(scope)
    playback_state._cleanup_scope(scope)

    assert "dev-1" not in playback_state._active_devices[scope]
    assert (scope, "dev-1") not in playback_state._instance_seqs
    assert (scope, "dev-1") not in playback_state._last_playing_instances
    assert playback_state._device_revs[(scope, "dev-1")] == 40

    res = playback_state.put_state(scope, {
        "device_id": "dev-1",
        "instance_id": "inst-2",
        "seq": 1,
        "track_id": "t1",
        "is_playing": True,
    })
    assert res is not None
    assert res["rev"] == 41
