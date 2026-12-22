"""Contracts at the image/network/account/process boundaries, without real accounts."""
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import time
from types import SimpleNamespace

from PIL import Image
import pytest

from shared.media.artwork import artwork_store
from shared.media.artwork_sources import adopt, observe, observed, safe_image_url, selection, verify
from shared.media.artwork_worker import ImageProcess, ImageRejected, transform
from shared.downloader.youtube.artwork import candidates, thumbnail
from shared.identity.user_context import user_context

VIDEO = 'abcdefghijk'
URL = 'https://i.ytimg.com/vi/abcdefghijk/maxresdefault.jpg'
CATALOG = 'https://cdn-images.dzcdn.net/images/cover/' + 'a' * 32 + '/1000x1000-000000-80-0-0.jpg'


def picture(size=(480, 360), color='red'):
    output = io.BytesIO()
    Image.new('RGB', size, color).save(output, 'PNG')
    return output.getvalue()


@pytest.mark.parametrize('overrides', [False, True])
def test_artwork_delta_caps_database_work_before_deduplicating(monkeypatch, overrides):
    from contextlib import contextmanager

    art = artwork_store()
    connect = art.connect
    with connect() as db:
        db.execute("INSERT INTO objects VALUES ('shared',200,200,'png',10)")
        if overrides:
            db.executemany("INSERT INTO overrides VALUES (?,'song','shared','manual',1)",
                           ((str(i),) for i in range(10000)))
        else:
            db.executemany("INSERT INTO refs(track_id,hash,source) VALUES (?,'shared','manual')",
                           ((str(i),) for i in range(10000)))

    before = art.change_state()
    with connect() as db:
        db.execute("UPDATE objects SET width=300 WHERE hash='shared'")
    after = art.change_state()

    @contextmanager
    def bounded():
        with connect() as db:
            db.set_progress_handler(lambda: 1, 35000)
            yield db

    monkeypatch.setattr(art, 'connect', bounded)
    assert art.changed_tracks(before, after) is None


def test_search_uses_existing_candidates_without_network_and_ignores_alternate_frames():
    rows = {'thumbnails': [{'url': URL, 'width': 720, 'height': 404},
                           {'url': URL.replace('maxresdefault', '1'), 'width': 1920, 'height': 1080},
                           {'url': URL.replace('maxresdefault', 'hqdefault'), 'width': 360, 'height': 202},
                           {'url': URL.replace('maxresdefault', 'sddefault')} ]}
    assert thumbnail(rows, 'fallback') == URL
    assert len(candidates(rows)) == 2
    assert candidates(rows)[0]['verified'] is False
    assert candidates({'thumbnails': [{'url': URL, 'width': float('inf'), 'height': 720}]}) == []


@pytest.mark.parametrize('url', [
    'http://i.ytimg.com/vi/abcdefghijk/maxresdefault.jpg',
    'https://i.ytimg.com.evil.test/vi/abcdefghijk/maxresdefault.jpg',
    'https://user:secret@i.ytimg.com/vi/abcdefghijk/maxresdefault.jpg',
    'https://i.ytimg.com:444/vi/abcdefghijk/maxresdefault.jpg',
    'https://i.ytimg.com/vi/zyxwvutsrqp/maxresdefault.jpg',
    'https://127.0.0.1/private',
])
def test_no_arbitrary_proxy_authority(url):
    assert not safe_image_url(url, video_id=VIDEO)


def test_selection_is_bound_to_account_video_and_cannot_be_forged():
    receipt = selection(VIDEO, 'deezer:track:1', CATALOG)
    assert verify(receipt, VIDEO) == CATALOG
    assert verify(receipt, 'zyxwvutsrqp') is None
    assert verify(receipt[:-1] + ('0' if receipt[-1] != '0' else '1'), VIDEO) is None
    with user_context('another'):
        assert verify(receipt, VIDEO) is None


def test_two_accounts_share_objects_but_not_manual_choices_or_tombstones():
    store = artwork_store()
    shared = store.put(picture())
    manual = store.put(picture(color='blue'))
    store.bind('song', shared, 'youtube')
    with user_context('alice'):
        store.bind_override('song', manual, 'manual')
        assert store.effective_ref('song')['hash'] == manual
    with user_context('bob'):
        assert store.effective_ref('song')['hash'] == shared
        store.bind_override('song', None, 'none')
        assert store.effective_path('song') is None
    with user_context('alice'):
        assert store.effective_ref('song')['hash'] == manual
    assert store.ref('song')['hash'] == shared
    with user_context('bob'):
        store.remap({'song': 'rekeyed'})
        assert store.effective_ref('rekeyed')['source'] == 'none'


def test_personal_rekey_never_copies_another_accounts_overrides_or_receipts():
    from shared.media.artwork_sources import schedule_selection, pending_selections
    store = artwork_store()
    store.bind('new', store.put(picture()), 'youtube')
    with user_context('bob'):
        store.bind_override('old', store.put(picture(color='blue')), 'manual')
        token = selection(VIDEO, 'deezer:track:1', CATALOG)
        schedule_selection('old', VIDEO, token)
    with user_context('alice'):
        store.remap({'old': 'new'})
    with user_context('bob'):
        assert store.effective_ref('new')['source'] == 'youtube'
        assert set(pending_selections()) == {'old'}


def test_rekeyed_receipt_is_retired_when_incoming_video_differs():
    from shared.media.artwork_sources import schedule_selection, pending_selections
    token = selection(VIDEO, 'deezer:track:1', CATALOG)
    schedule_selection('old', VIDEO, token)
    artwork_store().remap({'old': 'new'})
    assert not adopt('new', 'zyxwvutsrqp', token)
    assert pending_selections({'new'}, video_ids={'new': 'zyxwvutsrqp'}) == {}
    with artwork_store().connect() as db:
        assert db.execute('SELECT count(*) FROM selections').fetchone()[0] == 0


def test_manual_edit_wins_over_late_catalog_download(monkeypatch):
    store = artwork_store()
    store.bind('song', store.put(picture()), 'youtube')
    token = selection(VIDEO, 'deezer:track:1', CATALOG)
    def image(_, **kwargs):
        store.bind_override('song', None, 'none')
        return picture(color='green')
    monkeypatch.setattr('shared.media.artwork_sources.fetch_image', image)
    assert not adopt('song', VIDEO, token)
    assert store.effective_ref('song')['source'] == 'none'


def test_candidate_observations_survive_store_reopen_and_ignore_arbitrary_urls():
    observe(VIDEO, [{'url': URL, 'width': 1280, 'height': 720}])
    assert observed(VIDEO)[0]['url'] == URL
    observe(VIDEO, [{'url': 'https://evil.test/private', 'width': 4000, 'height': 4000}])
    assert observed(VIDEO)[0]['url'] == URL


def test_optional_source_observation_never_waits_for_a_busy_writer():
    import sqlite3
    store = artwork_store()
    observe(VIDEO, [{'url': URL, 'width': 1280, 'height': 720}])
    with store.connect() as busy:
        busy.execute('BEGIN IMMEDIATE')
        start = time.monotonic()
        # The resolver catches this optional cache failure and returns audio.
        with pytest.raises(sqlite3.OperationalError, match='locked'):
            observe(VIDEO, [{'url': URL, 'width': 1920, 'height': 1080}])
        assert time.monotonic() - start < .2


def test_canonical_variants_reuse_identical_bytes_and_hot_path_needs_no_sql(monkeypatch):
    store = artwork_store()
    digest = store.put(picture())
    results = [store.open_variant(digest, size, True) for size in (640, 960, 1280)]
    try:
        assert len({r.etag for r in results}) == 1
        assert len({r.file.read() for r in results}) == 1
    finally:
        for r in results:
            r.file.close()
    monkeypatch.setattr(store, 'connect', lambda: pytest.fail('warm hit queried SQLite'))
    hot = store.open_variant(digest, 960, True)
    hot.file.close()


def test_real_image_child_matches_transform_and_recovers_after_a_hang(tmp_path):
    source = tmp_path / 'source.png'
    source.write_bytes(picture())
    outputs = [(1280, False), (320, True)]
    expected = transform(source, outputs)
    assert [Image.open(io.BytesIO(jpeg)).size for jpeg in expected] == [(480, 360), (320, 320)]
    worker = ImageProcess(timeout=5, idle=.1)
    try:
        assert worker.transform(source, outputs) == expected
        # The picture itself can travel to the child instead of its path.
        assert worker.transform(picture(), outputs) == expected
        # Closing reaps rather than retaining decoded images.
        process = worker.process
        worker.close()
        assert process.poll() is not None
        worker.command = [sys.executable, '-c', 'import time; time.sleep(30)']
        worker.timeout = .15
        with pytest.raises(OSError, match='deadline'):
            worker.transform(source, outputs)
        assert worker.process is None
        worker.command = None
        worker.timeout = 5
        assert worker.transform(source, outputs) == expected
    finally:
        worker.close()


def test_a_refused_picture_keeps_the_child_and_its_other_work():
    worker = ImageProcess(timeout=5)
    try:
        worker.transform(picture(), [(160, False)])
        process = worker.process
        with pytest.raises(ImageRejected):
            worker.transform(b'not an image', [(160, False)])
        worker.transform(picture(), [(160, False)])
        assert worker.process is process and process.poll() is None
    finally:
        worker.close()


def test_an_idle_child_ends():
    worker = ImageProcess(timeout=5, idle=.1)
    try:
        worker.transform(picture(), [(160, False)])
        until = time.monotonic() + 5
        while worker.process and time.monotonic() < until:
            time.sleep(.02)
        assert worker.process is None
    finally:
        worker.close()


# A child that answers after the seconds in `outputs`, or dies when they are negative.
SLEEPER = '''import os,time
from shared.media import artwork_worker as w
def perform(request, data):
    seconds = request['outputs'][0][0]
    if seconds < 0:
        time.sleep(.3)
        os._exit(1)
    time.sleep(seconds)
    return {'sizes': [4]}, b'done'
w._perform = perform
w.main()
'''


def test_one_child_runs_several_jobs_at_once_and_interactive_ones_go_first():
    from concurrent.futures import ThreadPoolExecutor
    worker = ImageProcess(command=[sys.executable, '-c', SLEEPER], timeout=20, lanes=2)
    finished = []

    def job(name, seconds, background):
        worker.transform(b'x', [(seconds, False)], background=background)
        finished.append(name)

    try:
        worker.transform(b'x', [(0, False)])  # Started.
        process = worker.process
        with ThreadPoolExecutor(8) as pool:
            start = time.monotonic()
            pool.submit(job, 'a', .4, False)
            pool.submit(job, 'b', .4, False)
            while worker.lanes._busy < 2:
                time.sleep(.005)
            for n in range(2):
                pool.submit(job, f'recovery-{n}', .2, True)
            while len(worker.lanes._queue) < 2:
                time.sleep(.005)
            for n in range(2):
                pool.submit(job, f'cover-{n}', .2, False)
        elapsed = time.monotonic() - start
        assert set(finished[2:4]) == {'cover-0', 'cover-1'}, finished
        assert elapsed < 1.5, elapsed  # 1.6 s one at a time.
        assert worker.process is process
    finally:
        worker.close()


def test_a_stuck_job_costs_its_child_but_not_the_jobs_beside_it():
    from concurrent.futures import ThreadPoolExecutor
    worker = ImageProcess(command=[sys.executable, '-c', SLEEPER], timeout=20, lanes=3)
    try:
        worker.transform(b'x', [(0, False)])
        first = worker.process
        with ThreadPoolExecutor(2) as pool:
            beside = pool.submit(worker.transform, b'x', [(1, False)])
            stuck = pool.submit(worker.transform, b'x', [(30, False)], deadline=time.monotonic() + .3)
            with pytest.raises(OSError, match='deadline'):
                stuck.result()
            # New work goes to a healthy child while the old one finishes.
            assert worker.transform(b'x', [(0, False)]) == [b'done']
            assert worker.process is not first and first.poll() is None
            assert beside.result() == [b'done']
        assert first.poll() is not None
    finally:
        worker.close()


def test_a_crashed_child_fails_the_job_that_did_it_and_repeats_the_others():
    from concurrent.futures import ThreadPoolExecutor
    worker = ImageProcess(command=[sys.executable, '-c', SLEEPER], timeout=20, lanes=2)
    try:
        worker.transform(b'x', [(0, False)])
        with ThreadPoolExecutor(2) as pool:
            beside = pool.submit(worker.transform, b'x', [(.6, False)])
            while not worker.child.jobs:
                time.sleep(.005)
            crash = pool.submit(worker.transform, b'x', [(-1, False)])
            with pytest.raises(OSError):
                crash.result()
            assert beside.result() == [b'done']
    finally:
        worker.close()


@pytest.mark.parametrize('reply', ['flood', 'late', 'short'])
def test_real_image_child_reaps_its_pipes_after_invalid_or_late_replies(reply):
    script = {
        'flood': "import sys;sys.stdout.write('{}\\n'*1000);sys.stdout.flush()",
        'late': "import sys,time,json;r=json.loads(sys.stdin.readline());time.sleep(.5);"
                "print(json.dumps({'ok':True,'id':r['id']}),flush=True)",
        # Announces more bytes than it sends before it ends.
        'short': "import sys,json;r=json.loads(sys.stdin.readline());"
                 "print(json.dumps({'ok':True,'id':r['id'],'sizes':[99],'bytes':99})+'\\nabc',flush=True)",
    }[reply]
    child = ImageProcess(command=[sys.executable, '-c', script], timeout=.25 if reply != 'short' else 5)
    carried = []
    release = child._release
    child._release = lambda carrier, *args: carried.append(carrier) or release(carrier, *args)
    try:
        with pytest.raises(OSError):
            child.transform(picture(), [(160, False)])
        assert child.process is None
        assert carried and not any(c.reader.is_alive() or c.sender.is_alive() for c in carried)
        assert all(c.process.poll() is not None for c in carried)
    finally:
        child.close()


def test_downloader_deadline_includes_silent_child_and_unterminated_output():
    from shared.process_runner import run
    for code in ('import time; time.sleep(30)',
                 "import sys,time; sys.stdout.write('x'*2000000);sys.stdout.flush();time.sleep(30)"):
        start = time.monotonic()
        with pytest.raises(subprocess.TimeoutExpired):
            run([sys.executable, '-c', code], deadline=start + .25)
        assert time.monotonic() - start < 5
    code, output = run([sys.executable, '-c', "print('x'*2000000)"], deadline=time.monotonic() + 5)
    assert code == 0
    assert len(output.encode()) <= 65540


def test_downloader_callbacks_normalize_windows_line_endings():
    from shared.process_runner import run
    lines = []
    result, _ = run([sys.executable, '-c', "import sys;sys.stdout.buffer.write(b'READY\\r\\nnext\\n');sys.stdout.flush()"],
                    deadline=time.monotonic() + 5, on_line=lines.append)
    assert result == 0
    assert lines == ['READY', 'next']


def test_catalog_replay_is_leased_and_completion_is_atomic(monkeypatch):
    store = artwork_store()
    token = selection(VIDEO, 'deezer:track:1', CATALOG)
    calls = []
    def download(_, **kwargs):
        calls.append(1)
        # A concurrent/reentrant replay cannot claim the same attempt.
        assert not adopt('song', VIDEO, token)
        return picture(color='green')
    monkeypatch.setattr('shared.media.artwork_sources.fetch_image', download)
    assert adopt('song', VIDEO, token)
    assert not adopt('song', VIDEO, token)
    assert len(calls) == 1
    with store.connect() as db:
        row = db.execute('SELECT attempts,lease FROM selections WHERE track_id=?', ('song',)).fetchone()
    assert tuple(row) == (-1, None)
    assert store.effective_ref('song')['source'] == 'catalog'


def test_old_selection_cannot_publish_or_reschedule_a_newer_choice(monkeypatch):
    from shared.media.artwork_sources import schedule_selection
    old = selection(VIDEO, 'deezer:track:1', CATALOG)
    new = selection(VIDEO, 'deezer:track:2', CATALOG.replace('a'*32, 'b'*32))
    def download(_, **kwargs):
        schedule_selection('song', VIDEO, new)
        return picture()
    monkeypatch.setattr('shared.media.artwork_sources.fetch_image', download)
    assert not adopt('song', VIDEO, old)
    with artwork_store().connect() as db:
        row = db.execute('SELECT token,next_try FROM selections WHERE track_id=?', ('song',)).fetchone()
    assert tuple(row) == (new, 0)
    assert artwork_store().effective_ref('song') is None


def test_orphans_do_not_starve_later_selections_and_remap_copies_pending_intent():
    from shared.media.artwork_sources import pending_selections, schedule_selection
    token = selection(VIDEO, 'deezer:track:1', CATALOG)
    for i in range(12):
        schedule_selection(f'a-orphan-{i}', VIDEO, token)
    schedule_selection('z-valid', VIDEO, token)
    assert set(pending_selections({'z-valid'})) == {'z-valid'}
    artwork_store().remap({'z-valid': 'rekeyed'})
    assert set(pending_selections({'rekeyed'})) == {'rekeyed'}


def test_effective_tombstone_prevents_legacy_embedded_fallback(tmp_path, monkeypatch):
    from player.cover_manager import CoverFetchManager
    store = artwork_store()
    store.bind('song', store.put(picture()), 'youtube')
    store.bind_override('song', None, 'none')
    monkeypatch.setattr('player.cover_manager.DEFAULT_CACHE_DIR', str(tmp_path))
    manager = CoverFetchManager()
    try:
        assert manager.extract_now(SimpleNamespace(id='song', cover_source='youtube'), '/missing.mp3') is None
        assert manager.extract_now(SimpleNamespace(id='song', cover_source='none'), '/missing.mp3') is None
    finally:
        manager.executor.shutdown()


def test_transient_transform_failure_is_not_a_cacheable_placeholder(tmp_path, monkeypatch):
    from shared.api import app
    store = artwork_store()
    store.bind('song', store.put(picture()), 'youtube')
    track = SimpleNamespace(id='song', cover_source='youtube')
    monkeypatch.setattr(store, 'open_variant', lambda *args: (_ for _ in ()).throw(OSError('busy')))
    monkeypatch.setattr('shared.api.routes.playback._get_api', lambda: {
        'get_library': lambda: SimpleNamespace(get_cover_url=lambda _: store.path('song')),
        'get_track_by_id': lambda *_: track,
        'WEB_UI_PATH': str(tmp_path),
    })
    response = app.test_client().get('/api/static/cover/song?size=640')
    assert response.status_code == 503
    assert 'no-store' in response.headers['Cache-Control']
    assert response.headers['Retry-After'] == '2'


def test_files_left_by_versions_that_exchanged_them_on_disk_are_removed():
    cache = artwork_store().cache
    old, recent = cache / '.image-workers/.job-old', cache / '.image-http/.job-new'
    for job in (old, recent):
        job.mkdir(parents=True)
        (job / 'result.jpg').write_bytes(b'partial')
    os.utime(old, (time.time() - 90000,) * 2)
    artwork_store().variants.settle()
    assert not old.exists() and recent.exists()


def test_worker_deadline_already_includes_time_waiting_for_a_turn(tmp_path):
    worker = ImageProcess(timeout=5)
    start = time.monotonic()
    with worker.lanes.turn(start + 5):
        with pytest.raises(OSError, match='queue deadline'):
            worker.transform(tmp_path / 'source', [(320, True)], deadline=start + .1)
        assert time.monotonic() - start < 1
    assert worker.process is None and not worker.lanes._queue and not worker.lanes._busy
    worker.close()


def test_acquisition_cancel_probe_stops_silent_child_promptly():
    from shared.process_runner import run, acquisition_scope, AcquisitionCancelled
    start = time.monotonic()
    with acquisition_scope(lambda: time.monotonic() - start > .1):
        with pytest.raises(AcquisitionCancelled):
            run([sys.executable, '-c', 'import time;time.sleep(30)'], deadline=start + 30)
    assert time.monotonic() - start < 2


def test_repair_processes_share_cancellation_and_the_earliest_budget():
    from shared.collection.library_repair import _run
    from shared.process_runner import acquisition_scope, AcquisitionCancelled, media_budget
    start = time.monotonic()
    with acquisition_scope(lambda: time.monotonic() - start > .1):
        with pytest.raises(AcquisitionCancelled):
            _run([sys.executable, '-c', 'import time;time.sleep(30)'])
    assert time.monotonic() - start < 2
    @media_budget(.3)
    def remux():
        _run([sys.executable, '-c', 'import time;time.sleep(.15)'])
        _run([sys.executable, '-c', 'import time;time.sleep(30)'])
    start = time.monotonic()
    with pytest.raises(subprocess.TimeoutExpired):
        remux()
    assert time.monotonic() - start < 2


def test_a_picture_is_served_while_another_process_holds_the_cache(tmp_path):
    script = r'''
from shared.cooperative import patch_process, flush_writes
patch_process()
import gevent, subprocess, sys, time
from pathlib import Path
from shared.media import artwork_variants
from shared.media.artwork_variants import VariantCache
artwork_variants.QUOTA_LOCK_SECONDS = .6
root = Path(sys.argv[1])
root.mkdir()
locker = '''+"'''"+r'''import os,sys,time
f=open(sys.argv[1], 'w+b');f.write(b'0');f.flush();f.seek(0)
if os.name=='nt':
 import msvcrt;msvcrt.locking(f.fileno(),msvcrt.LK_LOCK,1)
else:
 import fcntl;fcntl.flock(f.fileno(),fcntl.LOCK_EX)
print('READY',flush=True);time.sleep(30)
'''+"'''"+r'''
jpeg = b'\xff\xd8drawn\xff\xd9'
name = 'a'*64+'-160-original-jpeg90-v1.jpg'
p = subprocess.Popen([sys.executable,'-c',locker,str(root/'.quota.lock')],stdout=subprocess.PIPE)
try:
 assert p.stdout.readline().strip()==b'READY'
 cache=VariantCache(root,root.parent/'originals')
 gaps, last = [], [time.monotonic()]
 def beat():
  while True:
   gevent.sleep(.005); now=time.monotonic(); gaps.append(now-last[0]); last[0]=now
 ticker=gevent.spawn(beat)
 start=time.monotonic()
 assert cache.open(name,lambda output: output.write(jpeg)).file.read()==jpeg
 # Until it can be written it is served from memory, not drawn again.
 assert cache.open(name,lambda _: 1/0).file.read()==jpeg
 assert time.monotonic()-start<.3
 assert flush_writes(5)
 assert not (root/name).exists() and not cache._pending
 ticker.kill()
 assert max(gaps)<.25, max(gaps)
finally:
 p.kill();p.wait(timeout=5);p.stdout.close()
cache.open(name,lambda output: output.write(jpeg)); assert flush_writes(5)
assert (root/name).read_bytes()==jpeg
'''
    root = Path(__file__).resolve().parents[1]
    result = subprocess.run([sys.executable, '-c', script, str(tmp_path / 'cache')], timeout=20, cwd=root,
                            env={**os.environ, 'PYTHONPATH': str(root)}, capture_output=True, text=True)
    assert result.returncode == 0, result.stderr[-3000:]


def test_packaged_entrypoint_dispatches_artwork_worker():
    root = Path(__file__).resolve().parents[1]
    # Windows build jobs use the actual frozen sidecar, local runs the entrypoint.
    binary = os.environ.get('SOUNDSIBLE_ENGINE_BIN')
    command = [str((root / binary).resolve())] if binary else [sys.executable, str(root / 'soundsible_engine.py')]
    child = subprocess.Popen([*command, '--artwork-worker'],
                             stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    source = picture()

    def ask(request, data=b''):
        child.stdin.write((json.dumps(request) + '\n').encode() + data)
        child.stdin.flush()
        reply = json.loads(child.stdout.readline())
        return reply, child.stdout.read(reply['bytes'])

    try:
        reply, body = ask({'id': 1, 'operation': 'transform', 'outputs': [[160, True]], 'bytes': len(source)}, source)
        assert reply == {'id': 1, 'ok': True, 'sizes': [len(body)], 'bytes': len(body)}
        assert Image.open(io.BytesIO(body)).size == (160, 160)
        # The packaged HTTP module must load and reject the reference before
        # doing I/O, rather than fail with a missing frozen import.
        reply, _ = ask({'id': 2, 'source': 'http://127.0.0.1/private', 'operation': 'fetch'})
        assert reply == {'id': 2, 'ok': False, 'error': 'ValueError', 'bytes': 0}
    finally:
        child.stdin.close()
        assert child.wait(timeout=5) == 0
        child.stdout.close()


@pytest.mark.parametrize('cancel', [False, True])
@pytest.mark.parametrize('startup_delay', [0, 2.2], ids=['normal-start', 'slow-start'])
def test_http_transport_stops_blocked_dns_and_leaves_no_reader(tmp_path, monkeypatch, cancel, startup_delay):
    import threading
    import requests
    from shared.media import artwork_sources as sources
    from shared.media.artwork_worker import http_worker
    marker = tmp_path / 'dns-started'
    command = f'''import socket,time
time.sleep({startup_delay!r})
from pathlib import Path
# Load the HTTP dependencies during warm-up, before the short DNS budget.
from shared.media import artwork_http, artwork_sources
from PIL import Image
def blocked(*a,**k):
 Path({str(marker)!r}).touch();time.sleep(30)
socket.getaddrinfo=blocked
from shared.media.artwork_worker import main
main()
'''
    http_worker.close()
    monkeypatch.setattr(http_worker, 'command', [sys.executable, '-c', command])
    stop = threading.Event()
    # Cancellation gets a longer deadline so an ordinary timeout cannot pass
    # as a successful cancellation. Both paths must finish within four seconds.
    monkeypatch.setattr(sources, 'IMAGE_DEADLINE_SEC', 15 if cancel else 2)
    def cancel_when_started():
        until = time.monotonic() + 15
        while time.monotonic() < until:
            if marker.exists():
                stop.set()
                return
            if stop.wait(.01):
                return
    watcher = threading.Thread(target=cancel_when_started) if cancel else None
    try:
        # A real IPC round trip acknowledges readiness within the worker's
        # normal startup budget. Inspection is local and does not contact DNS.
        assert http_worker.inspect(picture()) == {'width': 480, 'height': 360, 'format': 'PNG'}
        process, reader = http_worker.process, http_worker.child.reader
        assert not marker.exists(), 'Warm-up unexpectedly contacted DNS'
        if watcher:
            watcher.start()
        start = time.monotonic()
        with pytest.raises(requests.Timeout):
            sources.fetch_image(URL, video_id=VIDEO, stop=stop)
        elapsed = time.monotonic() - start
        assert marker.exists(), f'DNS not reached after warm-up ({elapsed=:.3f}, exit={process.poll()})'
        assert elapsed < 4, f'Artwork interruption took {elapsed:.3f}s ({cancel=})'
        if cancel:
            assert stop.is_set(), 'Request expired without observing cancellation'
        assert process.poll() is not None and not reader.is_alive()
        assert http_worker.process is None
    finally:
        stop.set()
        if watcher and watcher.ident is not None:
            watcher.join(timeout=1)
        http_worker.close()
    assert watcher is None or not watcher.is_alive()


def test_http_transport_deadline_includes_blocked_startup(monkeypatch):
    import requests
    from shared.media import artwork_sources as sources
    from shared.media.artwork_worker import http_worker
    http_worker.close()
    monkeypatch.setattr(http_worker, 'command', [sys.executable, '-c', 'import time; time.sleep(30)'])
    monkeypatch.setattr(sources, 'IMAGE_DEADLINE_SEC', 2)
    # The deadline is when the worker is abandoned; killing and reaping it
    # afterwards is bounded and slower on Windows runners.
    abandoned = []
    retire = http_worker._retire
    def recording_retire(child, stop=True):
        abandoned.append(time.monotonic())
        retire(child, stop)
    monkeypatch.setattr(http_worker, '_retire', recording_retire)
    start = time.monotonic()
    try:
        with pytest.raises(requests.Timeout) as failure:
            sources.fetch_image(URL, video_id=VIDEO)
        assert 'deadline' in str(failure.value.__cause__)
        assert abandoned and abandoned[0] - start < 3
        assert http_worker.process is None
    finally:
        http_worker.close()


def test_a_busy_transport_makes_callers_wait_and_a_missed_turn_is_not_an_attempt(monkeypatch):
    import threading
    from shared.media import artwork_sources as sources
    from shared.media.artwork_worker import http_worker
    monkeypatch.setattr(http_worker, 'command', [sys.executable, '-c', 'raise SystemExit("contacted")'])
    monkeypatch.setattr(sources, 'IMAGE_DEADLINE_SEC', .3)
    held = [http_worker.lanes.turn(time.monotonic() + 5) for _ in range(http_worker.lanes.lanes)]
    for turn in held:
        turn.__enter__()
    try:
        with pytest.raises(sources.ArtworkDeferred) as failure:
            sources.fetch_image(URL, video_id=VIDEO)
        assert not failure.value.contacted and http_worker.process is None
        # A lane that frees up within the deadline is used.
        monkeypatch.setattr(sources, 'IMAGE_DEADLINE_SEC', 5)
        monkeypatch.setattr(http_worker, '_exchange', lambda job, *_: {'ok': True, 'http': {'status': 404, 'retry_after': ''}})
        threading.Timer(.1, lambda: held.pop().__exit__(None, None, None)).start()
        assert sources.fetch_image(URL, video_id=VIDEO) is None
    finally:
        for turn in held:
            turn.__exit__(None, None, None)


def test_public_downloads_run_together_share_one_image_and_respect_each_host(monkeypatch):
    import threading
    from collections import Counter
    from concurrent.futures import ThreadPoolExecutor
    from shared.media import artwork_sources as sources
    from shared.media.artwork_worker import http_worker
    guard, running, peak, asked = threading.Lock(), Counter(), Counter(), Counter()

    def exchange(job, parts, deadline, check):
        url = json.loads(parts[0])['source']
        host = url.split('/')[2]
        with guard:
            asked[url] += 1
            for key in (host, 'all'):
                running[key] += 1
                peak[key] = max(peak[key], running[key])
        time.sleep(.1)
        with guard:
            running[host] -= 1
            running['all'] -= 1
        job.body = b'image'
        return {'ok': True, 'http': {'status': 200, 'retry_after': ''}}

    monkeypatch.setattr(http_worker, '_exchange', exchange)
    catalog = [CATALOG.replace('a' * 32, str(n) * 32) for n in range(6)]
    thumbnails = [URL.replace('maxresdefault', name) for name in ('hq720', 'sddefault', 'hqdefault')]
    calls = [(url, None) for url in catalog] + [(url, VIDEO) for url in thumbnails]
    with ThreadPoolExecutor(18) as pool:
        found = list(pool.map(lambda call: sources.fetch_image(call[0], video_id=call[1]), calls * 2))
    assert set(found) == {b'image'}
    assert set(asked.values()) == {1}
    assert peak['cdn-images.dzcdn.net'] == 2 and peak['all'] == 4


def test_http_transport_never_serializes_variant_transforms(tmp_path, monkeypatch):
    import threading
    import requests
    from shared.media import artwork_sources as sources
    from shared.media.artwork_worker import http_worker
    marker = tmp_path / 'blocked'
    command = f'''import socket,time
from pathlib import Path
def blocked(*a,**k):
 Path({str(marker)!r}).touch();time.sleep(30)
socket.getaddrinfo=blocked
from shared.media.artwork_worker import main
main()
'''
    http_worker.close()
    monkeypatch.setattr(http_worker, 'command', [sys.executable, '-c', command])
    transformer = ImageProcess(timeout=5)
    stop, errors = threading.Event(), []
    def fetch():
        try:
            sources.fetch_image(URL, video_id=VIDEO, stop=stop)
        except requests.Timeout:
            errors.append('cancelled')
    thread = threading.Thread(target=fetch)
    try:
        transformer.transform(picture(), [(320, True)])
        thread.start()
        until = time.monotonic() + 5
        while not marker.exists() and time.monotonic() < until:
            time.sleep(.01)
        assert marker.exists()
        start = time.monotonic()
        assert transformer.transform(picture(), [(640, True)])[0] and time.monotonic() - start < 2
    finally:
        stop.set()
        thread.join(timeout=3)
        http_worker.close()
        transformer.close()
    assert not thread.is_alive() and errors == ['cancelled']


@pytest.mark.parametrize('stuck', ['waiting', 'holding-the-interpreter'])
def test_a_child_does_not_outlive_its_parent(tmp_path, stuck):
    marker = tmp_path / 'child-pid'
    # Regular expression backtracking never releases the GIL, so the child
    # cannot notice its closed input: only the native watchdog ends it.
    work = 'time.sleep(60)' if stuck == 'waiting' else "re.match('(a+)+b', 'a' * 60)"
    child_code = f'''import os,re,time
from pathlib import Path
from shared.media import artwork_worker
def blocked(request, data):
 Path({str(marker)!r}).write_text(str(os.getpid()));{work}
artwork_worker._perform=blocked
artwork_worker.main()
'''
    parent_code = f'''from shared.media.artwork_worker import ImageProcess
worker=ImageProcess(command={[sys.executable, '-c', child_code]!r},timeout=2)
worker.fetch({URL!r})
'''
    parent = subprocess.Popen([sys.executable, '-c', parent_code], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    def alive(pid):
        try:
            return Path(f'/proc/{pid}/stat').read_text().rsplit(')', 1)[1].split()[0] != 'Z'
        except OSError:
            return False
    try:
        until = time.monotonic() + 5
        while not (marker.exists() and marker.read_text()) and parent.poll() is None and time.monotonic() < until:
            time.sleep(.01)
        pid = int(marker.read_text())
        parent.kill()
        parent.wait(timeout=5)
        if not Path('/proc/self/stat').exists():
            pytest.skip('looks for the child through /proc')
        until = time.monotonic() + 6
        while alive(pid) and time.monotonic() < until:
            time.sleep(.02)
        assert not alive(pid)
    finally:
        if parent.poll() is None:
            parent.kill()
        parent.wait(timeout=5)


@pytest.mark.parametrize('phase', ['body', 'headers'])
def test_real_http_trickle_respects_absolute_image_budget(tmp_path, monkeypatch, phase):
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
    import threading
    import requests
    from shared.media import artwork_sources as sources
    from shared.media.artwork_worker import http_worker
    class Slow(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass
        def do_GET(self):
            if self.path == '/fast':
                data = picture()
                self.send_response(200)
                self.send_header('Content-Length', str(len(data)))
                self.end_headers()
                self.wfile.write(data)
                return
            if phase == 'headers':
                try:
                    self.wfile.write(b'HTTP/1.1 200 OK\r\nX-Slow: ')
                    for _ in range(100):
                        self.wfile.write(b'x')
                        self.wfile.flush()
                        time.sleep(.02)
                    self.wfile.write(b'\r\n\r\n')
                except (BrokenPipeError, ConnectionResetError):
                    pass
                return
            self.send_response(200)
            self.end_headers()
            try:
                for _ in range(100):
                    self.wfile.write(b'x')
                    self.wfile.flush()
                    time.sleep(.02)
            except (BrokenPipeError, ConnectionResetError):
                pass
    server = ThreadingHTTPServer(('127.0.0.1', 0), Slow)
    server.daemon_threads = True
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    monkeypatch.setattr(sources, 'safe_image_url', lambda *a, **k: True)
    http_worker.close()
    # The production allowlist remains strict in both processes. Only this
    # explicit child command substitutes a loopback provider for the test.
    monkeypatch.setattr(http_worker, 'command', [sys.executable, '-c',
        'from shared.media import artwork_sources as s;s.safe_image_url=lambda *a,**k: True;'
        'from shared.media.artwork_worker import main;main()'])
    monkeypatch.setenv('HTTP_PROXY', 'http://127.0.0.1:9')
    try:
        assert sources.fetch_image(f'http://127.0.0.1:{server.server_port}/fast') == picture()
        monkeypatch.setattr(sources, 'IMAGE_DEADLINE_SEC', .15)
        start = time.monotonic()
        with pytest.raises(requests.Timeout):
            sources.fetch_image(f'http://127.0.0.1:{server.server_port}/image')
        assert time.monotonic() - start < 1
        assert http_worker.process is None
    finally:
        http_worker.close()
        server.shutdown()
        server.server_close()
        thread.join(timeout=2)


def test_source_429_persists_pause_without_more_requests(monkeypatch):
    from shared.media import artwork_sources as sources
    from shared.media.artwork_worker import http_worker
    calls = []
    def response(*a, **k):
        calls.append(1)
        return {'status': 429, 'retry_after': '3600', 'data': b''}
    monkeypatch.setattr(http_worker, 'fetch', response)
    for _ in range(3):
        with pytest.raises(sources.ArtworkDeferred) as failure:
            sources.fetch_image(URL, video_id=VIDEO)
        assert failure.value.seconds > 3500
    assert len(calls) == 1


def test_downloader_kills_a_descendant_even_when_its_parent_has_exited(tmp_path):
    from shared.process_runner import run, acquisition_scope, AcquisitionCancelled
    marker = tmp_path / 'escaped.txt'
    descendant = f"import time;from pathlib import Path;print('READY',flush=True);time.sleep(1);Path({str(marker)!r}).write_text('escaped')"
    parent = f"import subprocess,sys;subprocess.Popen([sys.executable,'-c',{descendant!r}])"
    ready = []
    def progress(line):
        if line == 'READY':
            ready.append(time.monotonic())
    # A startup timeout could pass without ever spawning the descendant on a
    # slow Windows runner. Wait for its handshake before cancelling the tree.
    with acquisition_scope(lambda: bool(ready) and time.monotonic() - ready[0] > .1):
        with pytest.raises(AcquisitionCancelled):
            run([sys.executable, '-c', parent], deadline=time.monotonic() + 10, on_line=progress)
    assert ready
    time.sleep(1.1)
    assert not marker.exists()
