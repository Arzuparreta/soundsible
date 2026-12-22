"""The engine process: no BLAS thread pool beside fork(), and a loop that cannot stall silently."""
import os
import subprocess
import sys
import textwrap
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
ENV = {key: value for key, value in os.environ.items() if key != "OPENBLAS_NUM_THREADS"}
ENV["PYTHONPATH"] = os.pathsep.join(filter(None, [str(ROOT), os.environ.get("PYTHONPATH")]))


def run_python(code: str, timeout: float = 60, env: dict | None = None) -> subprocess.CompletedProcess:
    return subprocess.run([sys.executable, "-c", textwrap.dedent(code)], capture_output=True, text=True,
                          timeout=timeout, env={**ENV, **(env or {})}, cwd=ROOT)


def isolated_dirs(root: Path) -> dict:
    return {f"SOUNDSIBLE_{name}_DIR": str(root / name.lower()) for name in ("CONFIG", "DATA", "CACHE", "LOG")}


@pytest.mark.skipif(not hasattr(os, "fork"), reason="gevent forks only where fork exists")
def test_forking_beside_numpy_matrix_products_never_hangs():
    # The 2026-10-28 freeze: gevent's fork() on the loop while native threads
    # ran NumPy products deadlocked in OpenBLAS's atfork handler. Without the
    # thread limit this hangs within seconds; faulthandler turns a hang into a
    # failure instead of a stuck test run.
    result = run_python('''
        from shared.cooperative import patch_process
        patch_process()
        import faulthandler, subprocess, sys, time
        import gevent
        import numpy as np
        a = np.random.rand(1024, 513).astype(np.float32)
        b = np.random.rand(513, 128).astype(np.float32)
        end = time.monotonic() + 4
        def products():
            while time.monotonic() < end:
                a @ b
        jobs = [gevent.get_hub().threadpool.spawn(products) for _ in range(3)]
        faulthandler.dump_traceback_later(30, exit=True)
        forks = 0
        while time.monotonic() < end:
            subprocess.run(["true"], check=True)
            forks += 1
        gevent.joinall(jobs)
        faulthandler.cancel_dump_traceback_later()
        assert forks > 50, forks
    ''')
    assert result.returncode == 0, result.stderr[-3000:]


@pytest.mark.skipif(not Path("/proc/self/task").is_dir(), reason="counts threads through /proc")
def test_the_engine_process_starts_no_blas_threads():
    result = run_python('''
        import os
        from shared.cooperative import patch_process
        patch_process()
        before = len(os.listdir("/proc/self/task"))
        import numpy as np
        np.ones((512, 512)) @ np.ones((512, 512))
        assert len(os.listdir("/proc/self/task")) == before, os.listdir("/proc/self/task")
    ''')
    assert result.returncode == 0, result.stderr


def test_a_stalled_loop_dumps_every_thread_and_exits_with_failure():
    result = run_python('''
        from shared.cooperative import patch_process, start_loop_watchdog
        patch_process()
        import gevent
        from gevent import monkey
        start_loop_watchdog(1.0, rearm_seconds=0.1)
        gevent.sleep(2)  # A loop that runs is never interrupted.
        print("healthy", flush=True)
        def stuck_in_native_code():
            monkey.get_original("time", "sleep")(30)
        stuck_in_native_code()
    ''')
    assert result.stdout.strip() == "healthy"
    assert result.returncode == 1
    assert "Timeout" in result.stderr
    assert "stuck_in_native_code" in result.stderr


def test_a_disarmed_watchdog_lets_a_slow_shutdown_finish():
    result = run_python('''
        from shared.cooperative import patch_process, start_loop_watchdog, stop_loop_watchdog
        patch_process()
        import gevent
        from gevent import monkey
        start_loop_watchdog(0.5, rearm_seconds=0.1)
        gevent.sleep(0.3)
        stop_loop_watchdog()
        monkey.get_original("time", "sleep")(1.5)
    ''')
    assert result.returncode == 0, result.stderr


def test_the_watchdog_needs_a_cooperative_process():
    result = run_python('''
        import time
        from shared.cooperative import start_loop_watchdog
        start_loop_watchdog(0.2)
        time.sleep(0.6)
    ''')
    assert result.returncode == 0, result.stderr


# #492: blocking file and SQLite work must leave the loop running. Each test
# arms the watchdog for 1 s and blocks for 1.5 s inside the work: run on the
# hub, the process exits with status 1 before the work returns.

def test_off_loop_work_leaves_the_loop_running_and_returns_its_result():
    result = run_python('''
        from shared.cooperative import patch_process, start_loop_watchdog, off_loop
        patch_process()
        import gevent
        from gevent import monkey
        blocking_sleep = monkey.get_original("time", "sleep")
        start_loop_watchdog(1.0, rearm_seconds=0.1)
        gevent.sleep(0.2)  # Armed.
        ticks = []
        ticker = gevent.spawn(lambda: [ticks.append(gevent.sleep(0.05)) for _ in range(1000)])
        def blocking(value):
            blocking_sleep(1.5)
            return value
        assert off_loop(blocking, 42) == 42
        assert len(ticks) > 10, len(ticks)
        def failing():
            raise ValueError("from the thread")
        try:
            off_loop(failing)
        except ValueError as exc:
            assert str(exc) == "from the thread"
        else:
            raise AssertionError("the thread's exception was lost")
        ticker.kill()
    ''')
    assert result.returncode == 0, result.stderr[-3000:]


def test_an_interrupted_caller_still_waits_for_its_off_loop_work():
    # The work may hold a pooled connection mid-transaction; the caller must
    # not return it while the thread still runs.
    result = run_python('''
        from shared.cooperative import patch_process, off_loop
        patch_process()
        import gevent
        from gevent import monkey
        blocking_sleep = monkey.get_original("time", "sleep")
        finished = []
        def work():
            blocking_sleep(0.5)
            finished.append(True)
        caller = gevent.spawn(off_loop, work)
        gevent.sleep(0.1)
        caller.kill(block=True)
        assert finished == [True], finished
        assert isinstance(caller.value, gevent.GreenletExit), caller.value
    ''')
    assert result.returncode == 0, result.stderr[-3000:]


def test_a_slow_whole_library_save_does_not_stall_the_loop(tmp_path):
    result = run_python(f'''
        from shared.cooperative import patch_process, start_loop_watchdog
        patch_process()
        import gevent
        from gevent import monkey
        from shared.collection import library_search
        from shared.database import DatabaseManager
        from shared.collection.models import LibraryMetadata, Track
        blocking_sleep = monkey.get_original("time", "sleep")
        original_sync = library_search.sync
        def slow_sync(conn):
            blocking_sleep(1.5)  # Slow storage inside the transaction.
            return original_sync(conn)
        library_search.sync = slow_sync
        db = DatabaseManager({str(tmp_path / "library.db")!r})
        tracks = [Track(id=f"t{{i}}", title=f"Song {{i}}", artist="Artist", album="Album", duration=180,
                        file_hash=f"t{{i}}", original_filename=f"t{{i}}.flac", file_size=10, bitrate=900,
                        format="flac") for i in range(50)]
        start_loop_watchdog(1.0, rearm_seconds=0.1)
        gevent.sleep(0.2)  # Armed.
        ticks = []
        ticker = gevent.spawn(lambda: [ticks.append(gevent.sleep(0.05)) for _ in range(1000)])
        assert db.replace_library(LibraryMetadata(version=1, tracks=tracks, playlists={{}}, settings={{}})) == 1
        assert len(ticks) > 10, len(ticks)
        assert len(db.load_library_metadata().tracks) == 50
        ticker.kill()
    ''', env=isolated_dirs(tmp_path))
    assert result.returncode == 0, result.stderr[-3000:]


def test_slow_cover_extraction_does_not_stall_the_loop(tmp_path):
    source = tmp_path / "song.mp3"
    source.write_bytes(b"not really audio")
    result = run_python(f'''
        from shared.cooperative import patch_process, start_loop_watchdog
        patch_process()
        import os
        from types import SimpleNamespace
        import gevent
        from gevent import monkey
        from shared.media.audio_files import AudioProcessor
        from player.cover_manager import CoverFetchManager
        blocking_sleep = monkey.get_original("time", "sleep")
        def slow_read(path):
            blocking_sleep(1.5)  # A tag read from a slow network share.
            return b"cover"
        AudioProcessor.extract_cover_art = staticmethod(slow_read)
        manager = CoverFetchManager()
        track = SimpleNamespace(id="song", title="Song")
        start_loop_watchdog(1.0, rearm_seconds=0.1)
        gevent.sleep(0.2)  # Armed.
        ticks = []
        ticker = gevent.spawn(lambda: [ticks.append(gevent.sleep(0.05)) for _ in range(1000)])
        manager._process_track(track, {str(source)!r})
        assert len(ticks) > 10, len(ticks)
        ticker.kill()
        with open(os.path.join(manager.covers_dir, "song.jpg"), "rb") as handle:
            assert handle.read() == b"cover"
    ''', env=isolated_dirs(tmp_path))
    assert result.returncode == 0, result.stderr[-3000:]


def test_deferred_writes_keep_their_order_and_cost_the_loop_nothing():
    result = run_python('''
        import logging, time
        from shared.cooperative import patch_process, write_behind, flush_writes
        patch_process()
        import gevent
        from gevent import monkey
        blocking_sleep = monkey.get_original("time", "sleep")
        logging.basicConfig()
        written = []
        def write(value):
            blocking_sleep(0.05)
            written.append(value)
        def broken():
            raise OSError("disk full")
        started = time.monotonic()
        write_behind(broken)
        for value in range(10):
            assert write_behind(write, value)
        assert time.monotonic() - started < 0.4, "the caller waited"
        ticks = []
        ticker = gevent.spawn(lambda: [ticks.append(gevent.sleep(0.01)) for _ in range(1000)])
        assert flush_writes(60)
        assert written == list(range(10)), written
        assert len(ticks) > 20, len(ticks)
        ticker.kill()
    ''')
    assert result.returncode == 0, result.stderr[-3000:]
    assert "disk full" in result.stderr


def test_a_failed_deferred_write_is_logged_from_the_loop():
    """Logging takes gevent locks. On the writer's native thread that built a
    second hub, which deadlocked with the main thread creating its first."""
    result = run_python('''
        import logging
        from shared.cooperative import flush_writes, on_loop, patch_process, write_behind
        patch_process()
        import gevent
        logged = []
        class Handler(logging.Handler):
            def emit(self, record):
                logged.append((on_loop(), str(record.exc_info[1])))
        logging.getLogger().addHandler(Handler())
        def broken():
            raise OSError("disk full")
        assert write_behind(broken)
        assert flush_writes(5)
        gevent.sleep(0.05)
        assert logged == [(True, "disk full")], logged
    ''')
    assert result.returncode == 0, result.stderr[-3000:]


def test_a_disk_that_never_answers_costs_deferred_writes_not_the_engine():
    result = run_python('''
        from shared import cooperative
        cooperative.patch_process()
        import gevent
        from gevent import monkey
        blocking_sleep = monkey.get_original("time", "sleep")
        cooperative._WRITE_BEHIND_MAX = 3
        assert cooperative.write_behind(blocking_sleep, 1.0)
        gevent.sleep(0.1)
        assert [cooperative.write_behind(int) for _ in range(5)] == [True, True, True, False, False]
        assert cooperative.flush_writes(0.1) is False
        assert cooperative.flush_writes(5) is True
    ''')
    assert result.returncode == 0, result.stderr[-3000:]


def test_the_loop_never_folds_a_databases_log(tmp_path):
    """SQLite folds the write-ahead log inside whichever commit fills it, and
    waits for the disk to do it. Under gevent that is a deferred write, and it
    leaves the stamp the library caches compare alone."""
    result = run_python(f'''
        from shared.cooperative import patch_process, flush_writes
        patch_process()
        import threading
        from shared import database
        folded = []
        fold = database._fold_log
        def watched(path):
            from gevent import monkey
            folded.append(monkey.get_original("threading", "get_ident")() != loop)
            fold(path)
        from gevent import monkey
        loop = monkey.get_original("threading", "get_ident")()
        database._fold_log = watched
        database._FOLD_LOG_AFTER = 20
        db = database.SQLiteFile({str(tmp_path / "x.db")!r})
        with db._get_connection() as conn:
            assert conn.execute("PRAGMA wal_autocheckpoint").fetchone()[0] == 0
            conn.execute("CREATE TABLE t (x)")
        for _ in range(45):
            with db._get_connection() as conn:
                conn.execute("INSERT INTO t VALUES (randomblob(2000))")
        with db._get_connection() as conn:
            before = conn.execute("PRAGMA data_version").fetchone()[0]
        assert flush_writes(60)
        assert folded == [True, True], folded
        with db._get_connection() as conn:
            assert conn.execute("PRAGMA data_version").fetchone()[0] == before
    ''', env=isolated_dirs(tmp_path))
    assert result.returncode == 0, result.stderr[-3000:]


def test_a_sleeping_disk_does_not_stop_the_loop_while_a_file_is_sent(tmp_path):
    song = tmp_path / "song.flac"
    song.write_bytes(os.urandom(700_000))
    result = run_python(f'''
        from shared.cooperative import patch_process
        patch_process()
        import gevent
        from gevent import monkey
        from flask import Flask, request, send_file
        from werkzeug.wsgi import FileWrapper
        from shared import file_serving
        blocking_sleep = monkey.get_original("time", "sleep")
        class Slow:
            def __init__(self, file): self.file = file
            def __getattr__(self, name): return getattr(self.file, name)
            def read(self, size):
                blocking_sleep(0.2)
                return self.file.read(size)
        app = Flask(__name__)
        app.before_request(lambda: file_serving.use_for(request.environ))
        @app.route("/song")
        def song():
            response = send_file({str(song)!r}, conditional=True)
            wrapper = response.response
            while not isinstance(wrapper, FileWrapper):
                wrapper = wrapper.iterable
            wrapper.file = Slow(wrapper.file)
            return response
        expected = open({str(song)!r}, "rb").read()
        file_serving.prime({str(song)!r})
        file_serving.prime("/no/such/file")
        ticks = []
        ticker = gevent.spawn(lambda: [ticks.append(gevent.sleep(0.02)) for _ in range(1000)])
        client = app.test_client()
        assert client.get("/song").data == expected
        assert len(ticks) > 20, len(ticks)
        part = client.get("/song", headers={{"Range": "bytes=300000-300099"}})
        assert part.status_code == 206 and part.data == expected[300000:300100]
        ticker.kill()
    ''')
    assert result.returncode == 0, result.stderr[-3000:]


def test_native_work_that_goes_off_the_loop_again_stays_on_its_thread():
    result = run_python('''
        from shared.cooperative import patch_process, off_loop, on_loop, write_behind, flush_writes

        patch_process()
        from gevent import monkey

        here = monkey.get_original("_thread", "get_ident")
        loop = here()

        def outer():
            return on_loop(), here(), off_loop(here)

        assert on_loop()
        away, thread, nested = off_loop(outer)
        assert (away, thread != loop, nested == thread) == (False, True, True)
        seen = []
        write_behind(lambda: seen.append((on_loop(), here() != loop, off_loop(here) == here())))
        assert flush_writes(60)
        assert seen == [(False, True, True)]
        assert on_loop(), "the loop keeps its own answer"
    ''')
    assert result.returncode == 0, result.stderr[-3000:]


def test_a_log_of_large_rows_is_folded_by_its_size(tmp_path):
    """One row of the library's state is a whole document. Counted as a row,
    four hundred of them left a log of 120 MB."""
    path = tmp_path / "x.db"
    result = run_python(f'''
        from shared.cooperative import patch_process, flush_writes
        patch_process()
        import os
        from shared import database
        database._FOLD_LOG_BYTES = 1024 * 1024
        db = database.SQLiteFile({str(path)!r})
        with db._get_connection() as conn:
            conn.execute("CREATE TABLE t (id INTEGER PRIMARY KEY, x)")
        largest = 0
        for _ in range(150):
            with db._get_connection() as conn:
                conn.execute("INSERT OR REPLACE INTO t VALUES (1, randomblob(100000))")
            assert flush_writes(60)
            largest = max(largest, os.stat({str(path) + "-wal"!r}).st_size)
        assert largest < 2 * 1024 * 1024, largest
        # Nor is it folded with every write once it has been that large.
        folded = []
        database._fold_log = lambda path: folded.append(path)
        for _ in range(5):
            with db._get_connection() as conn:
                conn.execute("INSERT OR REPLACE INTO t VALUES (1, 'small')")
        assert flush_writes(60) and len(folded) <= 1, folded
    ''', env=isolated_dirs(tmp_path))
    assert result.returncode == 0, result.stderr[-3000:]


def test_a_response_that_ends_early_ends_its_connection(tmp_path):
    """The engine's server keeps a connection open after a body that is shorter
    than it promised, unless the body ends with the reset that says so."""
    result = run_python('''
        from shared.cooperative import patch_process
        patch_process()
        import io, sys, time
        import requests
        from flask import Flask, Response
        from gevent.pywsgi import WSGIServer
        from shared.media.preview_cache import PreviewCutShort
        app = Flask(__name__)
        @app.route("/")
        def song():
            def body():
                yield b"x" * 1000
                raise PreviewCutShort("song", 1000)
            return Response(body(), headers={"Content-Length": "5000"})
        server = WSGIServer(("127.0.0.1", 0), app, log=None)
        server.start()
        started = time.monotonic()
        with requests.get(f"http://127.0.0.1:{server.server_port}/", stream=True, timeout=10) as response:
            try:
                received = b"".join(response.iter_content(100))
            except requests.RequestException:
                received = None
        assert received is None, len(received)
        assert time.monotonic() - started < 5
        server.stop()
    ''', env=isolated_dirs(tmp_path))
    assert result.returncode == 0, result.stderr[-3000:]
    assert "Traceback" not in result.stderr, result.stderr[-3000:]


def test_what_runs_between_a_tap_and_the_first_note_reads_the_disk_off_the_loop(tmp_path):
    """The stream URLs kept from before, and the questions the download pump and
    the clean-up ask for as long as the station runs."""
    result = run_python('''
        from shared.cooperative import patch_process
        patch_process()
        import sqlite3, time
        from gevent import monkey
        thread = monkey.get_original("_thread", "get_ident")
        loop, on_loop, watching = thread(), [], False
        def execute(self, sql, *args):
            if watching and thread() == loop and "PRAGMA" not in sql:
                on_loop.append(sql)
            return sqlite3.Connection.execute(self, sql, *args)
        from shared import database
        database._DatabaseConnection.execute = execute
        connect, plain = sqlite3.connect, type("Watched", (sqlite3.Connection,), {"execute": execute})
        sqlite3.connect = lambda *a, **k: connect(*a, **{"factory": plain, **k})
        db = database.instance_db()
        from shared.acquisition.download_queue import DownloadQueueManager
        from shared.collection import library_lifecycle
        queue = DownloadQueueManager()
        assert queue.has_pending() is False
        queue.add({"song_str": "one"}, user_id="ana")
        library_lifecycle.drain()
        watching = True
        now = time.time()
        db.set_cached_stream_url("dQw4w9WgXcQ", "https://cdn.invalid/a", "direct", now, now + 60)
        assert db.get_cached_stream_url("dQw4w9WgXcQ", "direct")["url"] == "https://cdn.invalid/a"
        db.invalidate_cached_stream_url("dQw4w9WgXcQ")
        assert db.get_cached_stream_url("dQw4w9WgXcQ", "direct") is None
        assert queue.has_pending() is True
        assert library_lifecycle.drain() == []
        assert not on_loop, on_loop
    ''', env=isolated_dirs(tmp_path))
    assert result.returncode == 0, result.stderr[-3000:]
