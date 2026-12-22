"""Artwork under the engine's real process model: no commit, `fsync` or wait on the loop."""
import os
from pathlib import Path
import subprocess
import sys
import textwrap

ROOT = Path(__file__).resolve().parents[1]

# Records, for every fsync, SQLite write and full file read of artwork code,
# whether it happened on the thread that serves requests.
PRELUDE = '''
from shared.cooperative import patch_process, flush_writes
patch_process()
import io, os, sqlite3, sys, time
from pathlib import Path
from types import SimpleNamespace
import gevent
from gevent import monkey
from PIL import Image
thread = monkey.get_original("_thread", "get_ident")
LOOP = thread()
on_loop, elsewhere = [], []

def note(what):
    (on_loop if thread() == LOOP else elsewhere).append(what)

fsync = os.fsync
os.fsync = lambda handle: (note("fsync"), fsync(handle))[1]

class Connection(sqlite3.Connection):
    def execute(self, sql, *args):
        if not sql.startswith("PRAGMA data_version"):
            note(sql.split(None, 1)[0])
        return super().execute(sql, *args)

    def executemany(self, sql, *args):
        note("many")
        return super().executemany(sql, *args)

    def __exit__(self, *failure):
        if self.in_transaction:
            note("COMMIT")
        return super().__exit__(*failure)

connect = sqlite3.connect
sqlite3.connect = lambda *args, **kwargs: connect(*args, **{"factory": Connection, **kwargs})

def jpeg(seed=0, size=(600, 400)):
    out = io.BytesIO()
    Image.effect_noise(size, 20 + seed).convert("RGB").save(out, "JPEG")
    return out.getvalue()

from shared.media.artwork import artwork_store
from shared.media import artwork_sources
from shared.identity.user_context import bind_user
gevent.get_hub()
bind_user("ana")
'''


def run(tmp_path, code):
    env = {**os.environ, "PYTHONPATH": str(ROOT),
           **{f"SOUNDSIBLE_{name}_DIR": str(tmp_path / name.lower()) for name in ("CONFIG", "DATA", "CACHE", "LOG", "MUSIC")}}
    result = subprocess.run([sys.executable, "-c", PRELUDE + textwrap.dedent(code)], env=env, cwd=tmp_path,
                            capture_output=True, text=True, timeout=60)
    assert result.returncode == 0, result.stderr[-4000:]
    return result.stdout


def test_a_cover_request_reads_writes_and_commits_off_the_loop(tmp_path):
    run(tmp_path, '''
        store = artwork_store()
        digest = store.put(jpeg())
        store.bind("song", digest, "youtube")
        store.bind_override("mine", digest, "manual")
        assert store.effective_ref("mine")["source"] == "manual"  # The account came along.
        assert store.effective_path("song") and store.path("song")
        variant = store.open_variant(digest, 320, True)
        assert Image.open(variant.file).size == (320, 320)
        assert flush_writes(10)
        kept = list(store.cache.glob("*.jpg"))
        assert len(kept) == 1, kept
        # Another process, or this one tomorrow: found on disk, not drawn.
        store.variants._recent.clear()
        variant = store.open_variant(digest, 320, True)
        assert os.fstat(variant.file.fileno()).st_size == variant.size
        variant.file.close()
        assert not on_loop, on_loop
        assert elsewhere.count("COMMIT") >= 4, elsewhere
        assert elsewhere.count("fsync") == 2, elsewhere  # The original, and the folder a manual choice names it in.
    ''')


def test_a_warm_cover_neither_changes_thread_nor_asks_the_index(tmp_path):
    run(tmp_path, '''
        store = artwork_store()
        digest = store.put(jpeg())
        store.bind("song", digest, "youtube")
        store.effective_ref("song")
        store.open_variant(digest, 320).file.close()
        assert flush_writes(10)
        store.effective_ref("song")
        elsewhere.clear()
        from shared.media import artwork_flow
        artwork_flow.off_loop = lambda *_: 1 / 0
        for _ in range(200):
            assert store.effective_ref("song")["hash"] == digest
            assert store.effective_path("song")
            store.open_variant(digest, 320).file.close()
        assert not on_loop and not elsewhere, (on_loop, elsewhere)
    ''')


def test_a_commit_elsewhere_is_seen_at_once(tmp_path):
    run(tmp_path, '''
        import subprocess
        store = artwork_store()
        store.bind("song", store.put(jpeg()), "youtube")
        assert store.effective_ref("song")["source"] == "youtube"
        subprocess.run([sys.executable, "-c", "; ".join((
            "from shared.media.artwork import artwork_store",
            "from shared.identity.user_context import bind_user",
            "bind_user('ana')",
            "artwork_store().bind_override('song', None, 'none')",
        ))], check=True)
        assert store.effective_ref("song")["source"] == "none"
        assert store.effective_path("song") is None
    ''')


def test_observing_a_video_never_waits_for_the_disk_and_is_answered_at_once(tmp_path):
    run(tmp_path, '''
        store = artwork_store()
        sleep = monkey.get_original("time", "sleep")
        write = artwork_sources._write_observation
        def slow(*args):
            sleep(.5)  # A busy hard drive.
            write(*args)
        artwork_sources._write_observation = slow
        url = "https://i.ytimg.com/vi/abcdefghijk/maxresdefault.jpg"
        start = time.monotonic()
        artwork_sources.observe("abcdefghijk", [{"url": url, "width": 1280, "height": 720}])
        assert artwork_sources.observed("abcdefghijk")[0]["url"] == url
        assert time.monotonic() - start < .3
        assert flush_writes(10)
        store.observations.clear()
        assert artwork_sources.observed("abcdefghijk")[0]["url"] == url
        assert not on_loop, on_loop
    ''')


def test_a_page_of_new_covers_leaves_the_loop_running_on_a_slow_disk(tmp_path):
    run(tmp_path, '''
        store = artwork_store()
        digests = [store.put(jpeg(n)) for n in range(24)]
        from shared.media import artwork_variants
        sleep = monkey.get_original("time", "sleep")
        update = artwork_variants.VariantCache._update
        batches = []
        def slow(self, entries):
            batches.append(len(entries))
            sleep(.4)
            update(self, entries)
        artwork_variants.VariantCache._update = slow
        gaps, last = [], [time.monotonic()]
        def beat():
            while True:
                gevent.sleep(.002)
                now = time.monotonic()
                gaps.append(now - last[0])
                last[0] = now
        ticker = gevent.spawn(beat)
        jobs = [gevent.spawn(store.open_variant, digest, 160) for digest in digests]
        gevent.joinall(jobs, raise_error=True)
        assert all(Image.open(job.value.file).size == (160, 107) for job in jobs)
        ticker.kill()
        assert flush_writes(15)
        assert len(list(store.cache.glob("*.jpg"))) == 24
        # What waited for the disk was written together.
        assert sum(batches) == 24 and len(batches) < 12, batches
        assert max(gaps) < .3, max(gaps)
        assert not on_loop, on_loop
    ''')


def test_two_requests_for_a_song_never_shown_read_its_file_once(tmp_path):
    run(tmp_path, '''
        from shared.media.audio_files import AudioProcessor
        from player.cover_manager import CoverFetchManager
        sleep = monkey.get_original("time", "sleep")
        reads = []
        def read(path):
            note("read")
            reads.append(path)
            sleep(.2)
            return jpeg()
        AudioProcessor.extract_cover_art = staticmethod(read)
        manager, track = CoverFetchManager.get_instance(), SimpleNamespace(id="song", title="Song", cover_source=None)
        source = Path("song.mp3")
        source.write_bytes(b"audio")
        manager.request_cover(track, embedded_cache_info=str(source))
        jobs = [gevent.spawn(manager.extract_now, track, str(source)) for _ in range(3)]
        gevent.joinall(jobs, raise_error=True)
        assert len(reads) == 1 and all(job.value for job in jobs), (reads, [job.value for job in jobs])
        assert artwork_store().path("song")
        assert not on_loop, on_loop
    ''')


def test_an_acknowledged_choice_survives_the_process_being_killed(tmp_path):
    run(tmp_path, '''
        import subprocess, signal
        Path("cover.jpg").write_bytes(jpeg())
        child = subprocess.run([sys.executable, "-c", "; ".join((
            "import os, signal",
            "from shared.media.artwork import artwork_store",
            "from shared.identity.user_context import bind_user",
            "bind_user('ana')",
            "store = artwork_store()",
            "digest = store.put_file('cover.jpg')",
            "store.bind('automatic', digest, 'youtube')",
            "store.bind_override('manual', digest, 'manual')",
            "os.kill(os.getpid(), signal.SIGKILL)",
        ))])
        assert child.returncode == -signal.SIGKILL
        store = artwork_store()
        assert store.path("automatic") and store.effective_ref("manual")["source"] == "manual"
        with store.connect() as db:
            assert db.execute("PRAGMA integrity_check").fetchone()[0] == "ok"
    ''')


def test_a_backup_after_a_kill_includes_what_is_only_in_the_log(tmp_path):
    run(tmp_path, '''
        store = artwork_store()
        store.bind_override("manual", store.put(jpeg()), "manual")
        Path("config").mkdir(exist_ok=True)
        assert (store.root / "index.sqlite3-wal").stat().st_size
        from shared.instance_backup import create_backup
        backup = create_backup(Path("backup").absolute(), {"config": "config", "data": "data"})
        copy = connect(backup / "data/artwork/index.sqlite3")
        assert copy.execute("SELECT source FROM overrides").fetchall() == [("manual",)]
        copy.close()
        assert not list(backup.rglob("*-wal"))
    ''')


def test_an_original_keeps_its_type_in_a_process_that_never_decodes(tmp_path):
    run(tmp_path, '''
        Image.MIME.clear()
        from flask import Flask
        from shared.api.routes import playback
        store = artwork_store()
        picture = jpeg()
        digest = store.put(picture)
        store.bind("song", digest, "youtube")
        track = SimpleNamespace(id="song", cover_source="youtube")
        playback._get_api = lambda: {
            "get_library": lambda: SimpleNamespace(get_cover_url=lambda _: store.effective_path("song")),
            "get_track_by_id": lambda *_: track, "WEB_UI_PATH": "."}
        app = Flask("covers")
        app.add_url_rule("/cover/<track_id>", view_func=playback.get_track_cover)
        response = app.test_client().get("/cover/song")
        assert response.mimetype == "image/jpeg" and response.data == picture
        part = app.test_client().get("/cover/song", headers={"Range": "bytes=2-9"})
        assert part.status_code == 206 and part.data == picture[2:10]
        assert app.test_client().get("/cover/song", headers={"If-None-Match": response.headers["ETag"]}).status_code == 304
        assert not on_loop, on_loop
    ''')


def test_what_a_person_chose_is_flushed_and_what_the_engine_worked_out_is_not(tmp_path):
    run(tmp_path, '''
        store = artwork_store()
        digest = store.put(jpeg())
        levels = []
        execute = Connection.execute
        def watch(self, sql, *args):
            if sql.startswith("PRAGMA synchronous="):
                levels.append(sql.split("=")[1])
            return execute(self, sql, *args)
        Connection.execute = watch
        def level(call, *args):
            levels.clear()
            call(*args)
            assert len(set(levels)) == 1, levels
            return levels[0]
        assert level(store.bind, "a", digest, "youtube") == "NORMAL"
        assert level(store.bind, "a", digest, "manual") == "FULL"
        assert level(store.bind, "b", None, "none") == "FULL"
        assert level(store.bind_override, "a", digest, "catalog") == "NORMAL"
        assert level(store.bind_override, "a", digest, "manual") == "FULL"
        assert level(store.remap, {"a": "c"}) == "FULL"
        cover = "https://cdn-images.dzcdn.net/images/cover/" + "a" * 32 + "/1000x1000-000000-80-0-0.jpg"
        assert level(artwork_sources.selection, "abcdefghijk", "deezer:track:1", cover) == "FULL"
        token = artwork_sources.selection("abcdefghijk", "deezer:track:1", cover)
        assert level(artwork_sources.schedule_selection, "a", "abcdefghijk", token) == "FULL"
        assert not on_loop, on_loop
    ''')
