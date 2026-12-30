"""Tests for HTTP error mapping, WSGI iterable cleanup, config atomicity, relay limits, and redirects."""

from __future__ import annotations

import errno
import logging
import socket
import sqlite3
import threading
import time

import pytest
from flask import Flask

import shared.api as api
from shared.api.errors import register_error_handlers
from shared.main.live.relay_server import RelayHandler, RelayTCPServer
from shared.url_utils import TooManyRedirectsError, safe_http_get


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


def test_safe_http_get_allows_podcast_redirect_chains_up_to_limit_and_raises_dedicated_error():
    class FakeResp:
        def __init__(self, status_code, headers):
            self.status_code = status_code
            self.headers = headers
            self.closed = False

        def close(self):
            self.closed = True

    def make_chain(hops):
        def fake_get(url, **_kwargs):
            step = int(url.rsplit("/", 1)[-1]) if url.rsplit("/", 1)[-1].isdigit() else 0
            if step < hops:
                return FakeResp(302, {"Location": f"https://public.example/{step + 1}"})
            return FakeResp(200, {})

        return fake_get

    # 8 redirects (> old limit of 5, <= default 20) succeeds.
    resp = safe_http_get("https://public.example/0", getter=make_chain(8))
    assert resp.status_code == 200

    # Exceeding 20 redirects raises TooManyRedirectsError, not ValueError.
    with pytest.raises(TooManyRedirectsError):
        safe_http_get("https://public.example/0", getter=make_chain(25))


def test_stream_enclosure_reports_too_many_redirects_distinct_from_invalid_url(isolated_runtime, monkeypatch):
    from shared.main.routes import podcasts as podcast_routes

    def too_many(*_args, **_kwargs):
        raise TooManyRedirectsError("Too many redirects")

    monkeypatch.setattr("shared.url_utils.safe_http_get", too_many)

    with api.app.test_request_context("/api/podcasts/enclosure"):
        body, status = podcast_routes.stream_enclosure("https://public.example/ep.mp3")

    assert status == 502
    assert body.get_json()["error"] == "Too many redirects"
