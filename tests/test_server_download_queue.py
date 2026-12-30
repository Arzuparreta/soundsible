"""Tests for download queue transient retries, durability PRAGMA, and pump resilience."""

from __future__ import annotations

import threading

from shared.acquisition import download_pump
from shared.acquisition.download_queue import DownloadQueueManager, MAX_AUTO_RETRIES


def test_download_queue_keeps_synchronous_full_in_wal_mode(tmp_path):
    mgr = DownloadQueueManager(storage_path=tmp_path / "download_queue.json", socketio=None)
    with mgr._connection() as conn:
        journal = conn.execute("PRAGMA journal_mode").fetchone()[0]
        sync_level = conn.execute("PRAGMA synchronous").fetchone()[0]
    assert str(journal).lower() == "wal"
    # SQLite PRAGMA synchronous=FULL reports 2 (NORMAL=1).
    assert sync_level == 2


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
    monkeypatch.setattr(download_pump.time, "sleep", lambda *_a, **_k: None)

    download_pump.process_queue_background(stop_event=stop)

    assert calls["n"] >= 2
    assert submitted == ["dl_job-1"]
    assert download_pump.queue_manager_dl.is_processing is False
