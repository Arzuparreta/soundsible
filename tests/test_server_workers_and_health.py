"""Tests for background worker supervision, degraded startup recovery, and /api/health."""

from __future__ import annotations

import threading
import time
from types import SimpleNamespace

import shared.api as api
from shared import work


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
