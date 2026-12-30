"""Unit coverage for shared.media.preview_cache: the disk cache, the transfers
that fill it, and the background prefetch worker that makes playback start fast.

The contract that matters for playback UX:
- only a *complete* byte stream is ever committed (a dropped client or a
  truncated upstream body must never poison the cache),
- a transfer cut off or refused halfway continues where it stopped,
- what one song suffers does not stop the others,
- one writer per video id,
- the cache stays under its size cap by evicting oldest-first,
- prefetch requests dedupe while a job is queued/in flight.
"""

import os
import json
from pathlib import Path
import subprocess
import sys
import textwrap
import threading
import time
from types import SimpleNamespace

import pytest

from shared.media import preview_cache
from shared.runtime import RuntimeConfig, configure_runtime, reset_runtime
from shared.media.ffmpeg_runtime import ffmpeg_executable

VID = "dQw4w9WgXcQ"


def _fragmented_mp4(path: Path, seconds: float = 1.25) -> None:
    subprocess.run(
        [
            ffmpeg_executable(), "-y", "-v", "error",
            "-f", "lavfi", "-i", f"sine=frequency=440:duration={seconds}",
            "-c:a", "aac", "-movflags", "frag_keyframe+empty_moov+default_base_moof",
            "-frag_duration", "200000",
            "-f", "mp4", str(path),
        ],
        check=True,
    )


def _packet_hashes(path: Path) -> list[str]:
    ffprobe = str(Path(ffmpeg_executable()).with_name("ffprobe"))
    result = subprocess.run(
        [
            ffprobe, "-v", "error", "-select_streams", "a:0",
            "-show_packets", "-show_entries", "packet=data_hash",
            "-show_data_hash", "md5", "-of", "json", str(path),
        ],
        check=True,
        capture_output=True,
        text=True,
    )
    return [packet["data_hash"] for packet in json.loads(result.stdout)["packets"]]


def _probe(path: Path) -> dict:
    ffprobe = str(Path(ffmpeg_executable()).with_name("ffprobe"))
    result = subprocess.run(
        [
            ffprobe, "-v", "error", "-select_streams", "a:0",
            "-show_entries", "stream=codec_name,duration", "-of", "json", str(path),
        ],
        check=True,
        capture_output=True,
        text=True,
    )
    return json.loads(result.stdout)["streams"][0]


def _patch_upstream(monkeypatch, fake_get):
    """Stand in for the pooled upstream session preview fetches go through."""
    monkeypatch.setattr(preview_cache, "upstream_session", lambda: SimpleNamespace(get=fake_get))
    monkeypatch.setattr(preview_cache, "_preview_is_decodable", lambda path: True)


@pytest.fixture
def runtime(tmp_path):
    reset_runtime()
    preview_cache.clear_upstream_backoff()
    with preview_cache._preparation_lock:
        preview_cache._preparation_failures.clear()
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
    yield runtime
    with preview_cache._preparation_lock:
        preview_cache._preparation_failures.clear()
    preview_cache.clear_upstream_backoff()
    reset_runtime()


class _FakeResponse:
    def __init__(self, data: bytes, content_type: str = "audio/webm", status_code: int = 200):
        self._data = data
        self.headers = {"Content-Length": str(len(data)), "Content-Type": content_type}
        self.status_code = status_code

    def raise_for_status(self):
        return None

    def iter_content(self, chunk_size):
        for i in range(0, len(self._data), chunk_size):
            yield self._data[i : i + chunk_size]

    def __enter__(self):
        return self

    def __exit__(self, *args):
        return False


def test_writer_commit_roundtrip(runtime):
    data = b"a" * 1000
    writer = preview_cache.open_writer(VID, "audio/mp4", len(data))
    assert writer is not None
    writer.write(data)
    assert writer.commit() is True

    cached = preview_cache.get_cached(VID)
    assert cached is not None
    path, content_type = cached
    assert content_type == "audio/mp4"
    assert path.read_bytes() == data


def test_mp4_commit_flattens_fragments_without_reencoding(runtime, tmp_path):
    source = tmp_path / "fragmented.mp4"
    _fragmented_mp4(source)
    original_packets = _packet_hashes(source)
    original_probe = _probe(source)
    raw = source.read_bytes()
    assert raw.count(b"mdat") > 1

    writer = preview_cache.open_writer(VID, "audio/mp4", len(raw))
    assert writer is not None
    writer.write(raw)
    assert writer.commit(preview_cache._preview_is_decodable) is True

    cached = preview_cache.get_cached(VID)
    assert cached is not None
    path, content_type = cached
    assert content_type == "audio/mp4"
    assert path.read_bytes().count(b"mdat") == 1
    # Packet hashes are the encoded AAC payload. Equality proves `-c copy`
    # changed only the MP4 container, not one frame of the audio stream.
    assert _packet_hashes(path) == original_packets
    normalized_probe = _probe(path)
    assert normalized_probe["codec_name"] == original_probe["codec_name"] == "aac"
    # Container duration rounding varies between ffmpeg versions. Keep it within
    # one 1024-sample AAC frame; the packet hashes above remain the exact proof
    # that the encoded stream itself did not change.
    assert float(normalized_probe["duration"]) == pytest.approx(float(original_probe["duration"]), abs=0.025)
    assert preview_cache.cached_metadata(VID)["layout"] == preview_cache.FLAT_MP4_LAYOUT


def test_legacy_mp4_normalizes_once_for_concurrent_readers(runtime, monkeypatch):
    root = preview_cache.preview_cache_dir()
    root.mkdir(parents=True)
    path = preview_cache._audio_path(VID)
    path.write_bytes(b"fragmented")
    preview_cache._meta_path(VID).write_text('{"content_type":"audio/mp4"}')
    calls = []

    def normalize(source, video_id):
        calls.append((source, video_id))
        time.sleep(0.05)
        output = root / "normalized.tmp"
        output.write_bytes(b"flat")
        return output

    monkeypatch.setattr(preview_cache, "_remux_flat_mp4", normalize)
    results = []
    threads = [threading.Thread(target=lambda: results.append(preview_cache.get_cached(VID))) for _ in range(2)]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join(timeout=2)

    assert len(calls) == 1
    assert len(results) == 2
    assert path.read_bytes() == b"flat"
    assert preview_cache.cached_metadata(VID)["layout"] == preview_cache.FLAT_MP4_LAYOUT


def test_failed_mp4_normalization_keeps_playable_source_and_is_not_retried(runtime, monkeypatch):
    root = preview_cache.preview_cache_dir()
    root.mkdir(parents=True)
    path = preview_cache._audio_path(VID)
    path.write_bytes(b"source")
    preview_cache._meta_path(VID).write_text('{"content_type":"audio/mp4"}')
    calls = []
    monkeypatch.setattr(preview_cache, "_remux_flat_mp4", lambda *_args: calls.append(True) or None)

    assert preview_cache.get_cached(VID) == (path, "audio/mp4")
    assert path.read_bytes() == b"source"
    assert preview_cache.cached_metadata(VID)["layout"] == preview_cache.SOURCE_LAYOUT
    assert preview_cache.get_cached(VID) == (path, "audio/mp4")
    assert calls == [True]


def test_new_mp4_commit_falls_back_to_the_valid_source(runtime, monkeypatch):
    monkeypatch.setattr(preview_cache, "_remux_flat_mp4", lambda *_args: None)
    writer = preview_cache.open_writer(VID, "audio/mp4", 6)
    assert writer is not None
    writer.write(b"source")

    assert writer.commit(lambda _path: True) is True
    path, content_type = preview_cache.get_cached(VID)
    assert path.read_bytes() == b"source"
    assert content_type == "audio/mp4"
    assert preview_cache.cached_metadata(VID)["layout"] == preview_cache.SOURCE_LAYOUT


def test_incomplete_stream_is_discarded(runtime):
    writer = preview_cache.open_writer(VID, "audio/mp4", 1000)
    writer.write(b"a" * 500)  # upstream said 1000 bytes; only 500 arrived
    assert writer.commit() is False
    assert preview_cache.get_cached(VID) is None
    assert not preview_cache._part_path(VID).exists()


def test_completed_but_undecodable_stream_is_discarded(runtime):
    writer = preview_cache.open_writer(VID, "audio/mp4", 3)
    assert writer is not None
    writer.write(b"bad")

    assert writer.commit(lambda path: False) is False
    assert preview_cache.get_cached(VID) is None


def test_abandon_cleans_up_and_releases_the_writer_slot(runtime):
    writer = preview_cache.open_writer(VID, "audio/mp4", 1000)
    assert preview_cache.open_writer(VID, "audio/mp4", 1000) is None  # exclusive
    writer.write(b"abc")
    writer.abandon()
    assert not preview_cache._part_path(VID).exists()
    assert preview_cache.get_cached(VID) is None
    # Slot released: a new writer can be claimed.
    retry = preview_cache.open_writer(VID, "audio/mp4", 1000)
    assert retry is not None
    retry.abandon()


def test_cached_file_refuses_new_writer(runtime):
    writer = preview_cache.open_writer(VID, "audio/mp4", 3)
    writer.write(b"abc")
    assert writer.commit() is True
    assert preview_cache.open_writer(VID, "audio/mp4", 3) is None


def test_oversized_file_is_not_cached(runtime, monkeypatch):
    monkeypatch.setenv("SOUNDSIBLE_PREVIEW_CACHE_MB", "1")
    too_big = (1024 * 1024 // 4) + 1  # > 25% of the cap
    assert preview_cache.open_writer(VID, "audio/mp4", too_big) is None


def test_cache_disabled_via_env(runtime, monkeypatch):
    monkeypatch.setenv("SOUNDSIBLE_PREVIEW_CACHE_MB", "0")
    assert preview_cache.open_writer(VID, "audio/mp4", 10) is None


def test_preparation_status_distinguishes_work_from_ready_bytes(runtime):
    assert preview_cache.preparation_status(VID).state == "cold"
    with preview_cache._pending_lock:
        preview_cache._pending.add((VID, True))
    try:
        assert preview_cache.preparation_status(VID).state == "pending"
    finally:
        with preview_cache._pending_lock:
            preview_cache._pending.discard((VID, True))

    writer = preview_cache.open_writer(VID, "audio/mp4", 3)
    assert writer is not None
    writer.write(b"abc")
    assert writer.commit()
    assert preview_cache.preparation_status(VID).state == "ready"


def test_preparation_failure_has_a_bounded_retry_window(runtime):
    preview_cache._record_preparation_failure(VID, "upstream_rejected", 30)
    status = preview_cache.preparation_status(VID)
    assert status.state == "unavailable"
    assert status.reason == "upstream_rejected"
    assert 1 <= status.retry_after <= 30


def test_streamable_requires_recent_rate_above_encoded_media_rate(runtime, monkeypatch):
    now = [0.0]
    monkeypatch.setattr(preview_cache.time, "monotonic", lambda: now[0])
    looked = []
    plays = [False, True]
    spool = SimpleNamespace(content_type="audio/mp4", starts_playing=lambda: looked.append(1) or plays[len(looked) - 1])
    state = preview_cache._FillState(VID)
    state.progressive_requested = True
    state.total_bytes = 1_000
    state.duration_seconds = 100  # encoded media rate = 10 bytes/sec

    now[0] = 5.0
    state.update(50)  # 5 s ahead at 10 B/s: too little, and too slow to keep up
    preview_cache._maybe_mark_streamable(state, spool)
    now[0] = 8.0
    state.update(80)  # 8 s ahead, but still arriving at only the media rate
    preview_cache._maybe_mark_streamable(state, spool)
    assert state.streamable is False
    assert looked == []

    now[0] = 10.0
    state.update(200)  # 30 B/s over the recent window, with 20 s buffered
    preview_cache._maybe_mark_streamable(state, spool)
    assert state.streamable is False, "enough bytes is not enough: they must play"
    preview_cache._maybe_mark_streamable(state, spool)
    assert state.streamable is True


def test_a_fast_source_starts_playing_at_once(runtime, monkeypatch):
    """No minimum wait: ten seconds of music in a tenth of a second is plenty."""
    now = [0.0]
    monkeypatch.setattr(preview_cache.time, "monotonic", lambda: now[0])
    state = preview_cache._FillState(VID)
    state.total_bytes, state.duration_seconds = 3_200_000, 200
    now[0] = 0.1
    state.update(160_000)
    preview_cache._maybe_mark_streamable(
        state, SimpleNamespace(content_type="audio/mp4", starts_playing=lambda: True))
    assert state.streamable is True


def test_lru_eviction_removes_oldest_first(runtime, monkeypatch):
    monkeypatch.setenv("SOUNDSIBLE_PREVIEW_CACHE_MB", "1")
    root = preview_cache.preview_cache_dir()
    root.mkdir(parents=True, exist_ok=True)
    now = time.time()
    for i, vid in enumerate(["aaaaaaaaaa1", "aaaaaaaaaa2", "aaaaaaaaaa3"]):
        path = root / f"{vid}{preview_cache.AUDIO_SUFFIX}"
        path.write_bytes(b"x" * (400 * 1024))
        (root / f"{vid}{preview_cache.META_SUFFIX}").write_text("{}")
        os.utime(path, (now - 100 + i, now - 100 + i))  # 1 is oldest

    preview_cache.enforce_cache_limit()  # 1200KB > 1024KB → evict the oldest

    assert not (root / f"aaaaaaaaaa1{preview_cache.AUDIO_SUFFIX}").exists()
    assert not (root / f"aaaaaaaaaa1{preview_cache.META_SUFFIX}").exists()
    assert (root / f"aaaaaaaaaa2{preview_cache.AUDIO_SUFFIX}").exists()
    assert (root / f"aaaaaaaaaa3{preview_cache.AUDIO_SUFFIX}").exists()


def test_download_to_cache_lands_complete_file(runtime, monkeypatch):
    data = b"z" * 5000

    def fake_get(url, **kwargs):
        assert kwargs.get("stream") is True
        return _FakeResponse(data)

    _patch_upstream(monkeypatch, fake_get)
    preview_cache._download_to_cache(VID, "http://example.invalid/stream")

    cached = preview_cache.get_cached(VID)
    assert cached is not None
    path, content_type = cached
    assert content_type == "audio/webm"
    assert path.read_bytes() == data


def test_download_to_cache_respects_upstream_backoff(runtime, monkeypatch):
    """Speculative fills must not keep hammering a refused upstream."""
    monkeypatch.setattr(preview_cache, "upstream_backoff_remaining", lambda *_args: 12)
    _patch_upstream(
        monkeypatch,
        lambda url, **kwargs: pytest.fail("backoff must skip the upstream request"),
    )

    preview_cache._download_to_cache(VID, "http://example.invalid/stream")


def test_acquisition_refreshes_one_rejected_url_before_declaring_outage(runtime, monkeypatch):
    calls = []

    def fake_get(url, **kwargs):
        calls.append(url)
        if url.endswith("/rejected"):
            return _FakeResponse(b"", status_code=403)
        return _FakeResponse(b"fresh-audio")

    _patch_upstream(monkeypatch, fake_get)
    refreshes = []

    cached, stream = preview_cache.acquire_cached(
        VID,
        lambda _vid: "http://example.invalid/rejected",
        refresh_resolver=lambda vid: refreshes.append(vid) or "http://example.invalid/fresh",
    )

    assert cached is not None
    assert stream is not None and stream.url.endswith("/fresh")
    assert calls == ["http://example.invalid/rejected", "http://example.invalid/fresh"]
    assert refreshes == [VID]
    assert preview_cache.upstream_backoff_remaining() == 0


def test_concurrent_playback_and_prefetch_share_one_whole_file_download(runtime, monkeypatch):
    """A deck and prefetch racing for one id must produce one CDN request."""
    data = b"single-flight" * 1024
    entered = threading.Event()
    release = threading.Event()
    calls = []

    class _BlockingResponse(_FakeResponse):
        def iter_content(self, chunk_size):
            entered.set()
            release.wait(timeout=5)
            yield data

    def fake_get(url, **kwargs):
        calls.append((url, kwargs["headers"]))
        return _BlockingResponse(data)

    _patch_upstream(monkeypatch, fake_get)
    results = []

    def acquire():
        results.append(preview_cache.ensure_cached(VID, "http://example.invalid/stream"))

    first = threading.Thread(target=acquire)
    second = threading.Thread(target=acquire)
    first.start()
    assert entered.wait(timeout=5)
    second.start()
    release.set()
    first.join(timeout=5)
    second.join(timeout=5)

    assert not first.is_alive()
    assert not second.is_alive()
    assert calls == [("http://example.invalid/stream", {"Range": "bytes=0-10485759"})]
    assert len(results) == 2
    assert all(result is not None and result[0].read_bytes() == data for result in results)


def test_different_preview_ids_never_download_from_upstream_in_parallel(runtime, monkeypatch):
    """Speculative work must yield the CDN lane before another song can fetch."""
    first_id = "aaaaaaaaaa1"
    second_id = "bbbbbbbbbb2"
    first_entered = threading.Event()
    release_first = threading.Event()
    calls = []

    class _SerialResponse(_FakeResponse):
        def __init__(self, video_id: str):
            super().__init__(video_id.encode() * 100)
            self.video_id = video_id

        def iter_content(self, chunk_size):
            if self.video_id == first_id:
                first_entered.set()
                release_first.wait(timeout=5)
            yield self._data

    def fake_get(url, **kwargs):
        video_id = url.rsplit("/", 1)[-1]
        calls.append(video_id)
        return _SerialResponse(video_id)

    _patch_upstream(monkeypatch, fake_get)
    first = threading.Thread(
        target=preview_cache.ensure_cached,
        args=(first_id, f"http://example.invalid/{first_id}"),
    )
    second = threading.Thread(
        target=preview_cache.ensure_cached,
        args=(second_id, f"http://example.invalid/{second_id}"),
    )
    first.start()
    assert first_entered.wait(timeout=5)
    second.start()

    # The second caller is alive but has not reached the CDN while the first
    # complete-file transfer owns the station-wide slot.
    time.sleep(0.05)
    assert calls == [first_id]
    release_first.set()
    first.join(timeout=5)
    second.join(timeout=5)

    assert calls == [first_id, second_id]
    assert preview_cache.get_cached(first_id) is not None
    assert preview_cache.get_cached(second_id) is not None


def test_playback_is_in_line_for_upstream_before_its_thread_runs(runtime, monkeypatch):
    """A lane released before the playback thread starts still goes to playback.

    The playback thread is held back here, which is what a busy station does
    to it for a few milliseconds. Until the fill joined the line on the
    caller's thread, the waiting prefetch took the lane and the listener's
    track downloaded last.
    """
    first_id, queued_id, selected_id = "prefetch101", "prefetch102", "selected101"
    first_chunk = threading.Event()
    release_first = threading.Event()
    calls = []

    class _HeldResponse(_FakeResponse):
        def __init__(self, video_id: str):
            super().__init__(video_id.encode() * 20_000)
            self.video_id = video_id

        def iter_content(self, chunk_size):
            yield self._data[:chunk_size]
            if self.video_id == first_id:
                first_chunk.set()
                release_first.wait(timeout=5)
            yield self._data[chunk_size:]

    def fake_get(url, **kwargs):
        video_id = url.rsplit("/", 1)[-1].split("?", 1)[0]
        calls.append(video_id)
        return _HeldResponse(video_id)

    _patch_upstream(monkeypatch, fake_get)

    def run_speculative():
        try:
            preview_cache.ensure_cached(first_id, f"http://example.invalid/{first_id}", keep_warm=True)
        except preview_cache.PreviewFillCancelled:
            pass

    speculative = threading.Thread(target=run_speculative)
    speculative.start()
    assert first_chunk.wait(timeout=2)
    queued = threading.Thread(
        target=preview_cache.ensure_cached,
        args=(queued_id, f"http://example.invalid/{queued_id}"),
        kwargs={"keep_warm": True},
    )
    queued.start()
    deadline = time.monotonic() + 5
    while True:
        with preview_cache._upstream_gate:
            if any(item[1].video_id == queued_id for item in preview_cache._upstream_waiters):
                break
        assert time.monotonic() < deadline
        time.sleep(0.005)

    playback_may_start = threading.Event()
    real_thread = threading.Thread

    class _LatePlaybackThread(real_thread):
        def start(self):
            if not self.name.startswith("preview-playback-"):
                return super().start()
            real_thread(target=lambda: (playback_may_start.wait(timeout=5), real_thread.start(self))).start()

    monkeypatch.setattr(preview_cache.threading, "Thread", _LatePlaybackThread)
    handle = preview_cache.start_progressive(
        selected_id,
        f"http://example.invalid/{selected_id}?clen=220000&dur=120&mime=audio%2Fwebm",
    )
    monkeypatch.setattr(preview_cache.threading, "Thread", real_thread)
    release_first.set()
    speculative.join(timeout=5)
    # The lane is free and the prefetch is waiting; playback has not run yet.
    time.sleep(0.2)
    assert calls == [first_id]
    playback_may_start.set()
    assert handle.state.done.wait(timeout=5)
    queued.join(timeout=5)
    handle.close()

    assert calls == [first_id, selected_id, queued_id]
    with preview_cache._upstream_gate:
        assert preview_cache._upstream_waiters == []


def test_explicit_playback_preempts_unobserved_prefetch_without_overlapping_upstreams(runtime, monkeypatch):
    first_id = "prefetch001"
    queued_id = "prefetch002"
    selected_id = "selected001"
    first_chunk = threading.Event()
    release_first = threading.Event()
    active = 0
    max_active = 0
    calls = []
    guard = threading.Lock()

    class _PreemptibleResponse(_FakeResponse):
        def __init__(self, video_id: str):
            super().__init__(video_id.encode() * 20_000)
            self.video_id = video_id

        def iter_content(self, chunk_size):
            nonlocal active, max_active
            with guard:
                active += 1
                max_active = max(max_active, active)
            try:
                yield self._data[:chunk_size]
                if self.video_id == first_id:
                    first_chunk.set()
                    release_first.wait(timeout=5)
                yield self._data[chunk_size:]
            finally:
                with guard:
                    active -= 1

    def fake_get(url, **kwargs):
        video_id = url.rsplit("/", 1)[-1].split("?", 1)[0]
        calls.append(video_id)
        return _PreemptibleResponse(video_id)

    _patch_upstream(monkeypatch, fake_get)
    preempted = []

    def run_speculative():
        try:
            preview_cache.ensure_cached(
                first_id,
                f"http://example.invalid/{first_id}",
                keep_warm=True,
            )
        except preview_cache.PreviewFillCancelled:
            preempted.append(first_id)

    speculative = threading.Thread(target=run_speculative)
    speculative.start()
    assert first_chunk.wait(timeout=2)

    queued = threading.Thread(
        target=preview_cache.ensure_cached,
        args=(queued_id, f"http://example.invalid/{queued_id}"),
        kwargs={"keep_warm": True},
    )
    queued.start()

    handle = preview_cache.start_progressive(
        selected_id,
        f"http://example.invalid/{selected_id}?clen=220000&dur=120&mime=audio%2Fwebm",
    )
    # `start_progressive` returns before its playback thread has asked for the
    # upstream lane, and the lane goes to the best waiter present when it is
    # released. Releasing it in that gap hands it to the queued prefetch, which
    # is what a loaded runner did (calls == [first, queued, selected]). Wait
    # for both to be in line, so this asserts the priority and not a thread's
    # start-up time.
    deadline = time.monotonic() + 5
    while True:
        with preview_cache._upstream_gate:
            waiting = {token[1].video_id for token in preview_cache._upstream_waiters}
        if {selected_id, queued_id} <= waiting:
            break
        assert time.monotonic() < deadline, waiting
        time.sleep(0.005)
    release_first.set()
    assert handle.state.done.wait(timeout=5)
    speculative.join(timeout=5)
    queued.join(timeout=5)
    handle.close()

    assert calls == [first_id, selected_id, queued_id]
    assert preempted == [first_id]
    assert max_active == 1
    assert preview_cache.get_cached(first_id) is None
    assert preview_cache.get_cached(selected_id) is not None
    assert preview_cache.get_cached(queued_id) is not None


def test_request_prefetch_dedupes_and_downloads(runtime, monkeypatch):
    data = b"q" * 2048
    _patch_upstream(monkeypatch, lambda url, **kw: _FakeResponse(data))
    release = threading.Event()

    def resolver(vid: str) -> str:
        release.wait(timeout=5)
        return "http://example.invalid/stream"

    first = preview_cache.request_prefetch([VID], download=True, resolver=resolver)
    second = preview_cache.request_prefetch([VID], download=True, resolver=resolver)
    assert first == [VID]
    assert second == []  # still queued/in flight → deduped
    assert preview_cache.preparation_status(VID).state == "pending"

    release.set()
    deadline = time.time() + 5
    while time.time() < deadline and not preview_cache.get_cached(VID):
        time.sleep(0.05)
    cached = preview_cache.get_cached(VID)
    assert cached is not None
    assert cached[0].read_bytes() == data
    assert preview_cache.preparation_status(VID).state == "ready"

    # Already cached → a new download request is a no-op.
    assert preview_cache.request_prefetch([VID], download=True, resolver=resolver) == []


def test_background_prefetch_uses_the_same_rejection_refresh_as_playback(runtime, monkeypatch):
    video_id = "fallback001"
    calls = []

    def fake_get(url, **kwargs):
        calls.append(url)
        if url.endswith("/fast"):
            return _FakeResponse(b"", status_code=403)
        return _FakeResponse(b"verified-audio")

    _patch_upstream(monkeypatch, fake_get)
    refreshed = []
    queued = preview_cache.request_prefetch(
        [video_id],
        download=True,
        resolver=lambda _vid: "http://example.invalid/fast",
        refresh_resolver=lambda vid: refreshed.append(vid) or "http://example.invalid/fallback",
    )

    assert queued == [video_id]
    deadline = time.time() + 5
    while time.time() < deadline and preview_cache.preparation_status(video_id).state == "pending":
        time.sleep(0.05)

    assert preview_cache.preparation_status(video_id).state == "ready"
    assert calls == ["http://example.invalid/fast", "http://example.invalid/fallback"]
    assert refreshed == [video_id]


def _wait_until(predicate, timeout=5.0):
    deadline = time.time() + timeout
    while time.time() < deadline and not predicate():
        time.sleep(0.02)
    return predicate()


def test_prefetch_jobs_resolve_as_the_user_who_queued_them(runtime, monkeypatch):
    """A worker thread has nobody bound; the resolver must still run as the requester.

    The resolver is route code: on a fresh engine its first `get_downloader()`
    builds the downloader from the requesting user's core, which raises
    `NoUserBound` without a user. That failed every "prepare the next song"
    request after each restart, until some ordinary request happened to build
    the downloader first.
    """
    from shared.identity.user_context import require_user_id, user_context

    _patch_upstream(monkeypatch, lambda url, **kw: _FakeResponse(b"next-song"))
    seen = {}

    def resolver(vid: str) -> str:
        seen[vid] = require_user_id()
        return "http://example.invalid/stream"

    with user_context("alice"):
        assert preview_cache.request_prefetch(["aliceNext01"], download=True, resolver=resolver) == ["aliceNext01"]
    with user_context("bob"):
        assert preview_cache.request_prefetch(["bobWarmUrl1"], download=False, resolver=resolver) == ["bobWarmUrl1"]

    assert _wait_until(lambda: preview_cache.get_cached("aliceNext01") is not None)
    assert _wait_until(lambda: "bobWarmUrl1" in seen)
    assert seen == {"aliceNext01": "alice", "bobWarmUrl1": "bob"}
    assert preview_cache.preparation_status("aliceNext01").state == "ready"


def test_a_prefetch_queued_with_nobody_bound_runs_with_nobody_bound(runtime):
    from shared.identity.user_context import current_user_id, user_context

    seen = {}
    with user_context("alice"):
        preview_cache.request_prefetch(
            ["aliceFirst1"], download=False, resolver=lambda vid: seen.setdefault(vid, current_user_id())
        )
    assert _wait_until(lambda: "aliceFirst1" in seen)
    with user_context(None):
        preview_cache.request_prefetch(
            ["unboundJob1"], download=False, resolver=lambda vid: seen.setdefault(vid, current_user_id())
        )

    assert _wait_until(lambda: "unboundJob1" in seen)
    assert seen == {"aliceFirst1": "alice", "unboundJob1": None}


def test_progressive_fill_refreshes_a_rejected_url_as_the_listener(runtime, monkeypatch):
    from shared.identity.user_context import require_user_id, user_context

    def fake_get(url, **kwargs):
        if url.endswith("/rejected"):
            return _FakeResponse(b"", status_code=403)
        return _FakeResponse(b"fresh-audio")

    _patch_upstream(monkeypatch, fake_get)
    refreshed_as = []

    def refresh(vid: str) -> str:
        refreshed_as.append(require_user_id())
        return "http://example.invalid/fresh"

    with user_context("alice"):
        handle = preview_cache.start_progressive(
            VID, "http://example.invalid/rejected", refresh_resolver=refresh
        )
    try:
        assert _wait_until(lambda: handle.done)
    finally:
        handle.close()

    assert refreshed_as == ["alice"]
    assert preview_cache.get_cached(VID)[0].read_bytes() == b"fresh-audio"


def test_a_progressive_reader_keeps_the_source_layout_only_if_it_came_first():
    streamed = preview_cache._FillState(VID)
    assert streamed.pin_source_layout() is True
    assert streamed.begin_commit() is False

    waited = preview_cache._FillState(VID)
    assert waited.begin_commit() is True
    assert waited.pin_source_layout() is False


def _seed_source_layout(runtime, *, idle_seconds: float) -> Path:
    root = preview_cache.preview_cache_dir()
    root.mkdir(parents=True, exist_ok=True)
    path = preview_cache._audio_path(VID)
    _fragmented_mp4(path)
    preview_cache._meta_path(VID).write_text(json.dumps({
        "content_type": "audio/mp4",
        "layout": preview_cache.SOURCE_LAYOUT,
        "size": path.stat().st_size,
    }))
    _age(path, idle_seconds)
    return path


def _age(path: Path, seconds: float) -> None:
    then = time.time() - seconds
    os.utime(path, (then, then))


def test_an_idle_source_layout_is_flattened_for_a_new_playback(runtime):
    idle = preview_cache._SOURCE_FLATTEN_IDLE_SEC + 60
    path = _seed_source_layout(runtime, idle_seconds=idle)
    original_packets = _packet_hashes(path)

    # A request that does not start at byte 0 is somebody inside the song.
    assert preview_cache.get_cached(VID) == (path, "audio/mp4")
    assert path.read_bytes().count(b"moof") > 0

    _age(path, idle)
    assert preview_cache.get_cached(VID, from_start=True) == (path, "audio/mp4")
    assert path.read_bytes().count(b"moof") == 0
    assert path.read_bytes().count(b"mdat") == 1
    assert _packet_hashes(path) == original_packets
    meta = preview_cache.cached_metadata(VID)
    assert meta["layout"] == preview_cache.FLAT_MP4_LAYOUT
    assert meta["size"] == path.stat().st_size


def test_a_recently_served_source_layout_keeps_its_offsets(runtime):
    path = _seed_source_layout(runtime, idle_seconds=60)
    before = path.read_bytes()

    assert preview_cache.get_cached(VID, from_start=True) == (path, "audio/mp4")
    assert path.read_bytes() == before
    assert preview_cache.cached_metadata(VID)["layout"] == preview_cache.SOURCE_LAYOUT


def test_lookups_that_serve_nothing_do_not_hold_a_source_layout(runtime):
    # The drive: a fragmented preview prefetched seconds before every play was
    # never "idle", so it was never flattened, and the iPhone took ten seconds
    # to start it and could not seek near its end.
    idle = preview_cache._SOURCE_FLATTEN_IDLE_SEC + 60
    path = _seed_source_layout(runtime, idle_seconds=idle)

    # Prefetch, DJ analysis and status checks all ask whether the file is there.
    for _ in range(3):
        assert preview_cache.get_cached(VID) == (path, "audio/mp4")
    assert preview_cache.get_cached(VID, from_start=True) == (path, "audio/mp4")

    assert path.read_bytes().count(b"moof") == 0
    assert preview_cache.cached_metadata(VID)["layout"] == preview_cache.FLAT_MP4_LAYOUT


def test_serving_bytes_is_what_keeps_a_source_layout(runtime):
    idle = preview_cache._SOURCE_FLATTEN_IDLE_SEC + 60
    path = _seed_source_layout(runtime, idle_seconds=idle)
    before = path.read_bytes()

    preview_cache.mark_served(VID)

    assert preview_cache.get_cached(VID, from_start=True) == (path, "audio/mp4")
    assert path.read_bytes() == before
    assert preview_cache.cached_metadata(VID)["layout"] == preview_cache.SOURCE_LAYOUT


def test_a_failed_source_flatten_is_not_retried(runtime, monkeypatch):
    idle = preview_cache._SOURCE_FLATTEN_IDLE_SEC + 60
    path = _seed_source_layout(runtime, idle_seconds=idle)
    before = path.read_bytes()
    calls = []
    monkeypatch.setattr(preview_cache, "_remux_flat_mp4", lambda *_args: calls.append(True) or None)

    assert preview_cache.get_cached(VID, from_start=True) == (path, "audio/mp4")
    _age(path, idle)
    assert preview_cache.get_cached(VID, from_start=True) == (path, "audio/mp4")

    assert calls == [True]
    assert path.read_bytes() == before
    meta = preview_cache.cached_metadata(VID)
    assert meta["layout"] == preview_cache.SOURCE_LAYOUT
    assert meta["flatten_failed"] is True


# ── One transfer, whatever happens to it ─────────────────────────────────────


class _Cdn:
    """Serves songs by range, like googlevideo, with faults on demand.

    `limited` visitors get the first MiB and are refused the rest; `drop_after`
    ends one connection early after that many bytes. Requests for more than it
    sends at full speed are recorded in `throttled`.
    """

    def __init__(self, songs):
        self.songs = songs
        self.asked, self.throttled = [], []
        self.limited, self.dead = set(), set()
        self.drop_after = None

    def get(self, url, *, headers, **kwargs):
        song, _, query = url.rsplit("/", 1)[-1].partition("?")
        first, last = headers["Range"].removeprefix("bytes=").split("-")
        offset, end = int(first), int(last or 10 ** 12) + 1
        if end - offset > 10 * 1024 * 1024:
            self.throttled.append(headers["Range"])
        self.asked.append((song, query, offset))
        data = self.songs[song]
        if query in self.dead or (query in self.limited and offset >= 1024 * 1024):
            return _FakeResponse(b"", status_code=403)
        body = data[offset:end]
        if query in self.limited:
            body = data[offset:min(end, 1024 * 1024)]
        elif self.drop_after is not None:
            body, self.drop_after = body[:self.drop_after], None
        response = _FakeResponse(body, "audio/webm", 206)
        response.headers["Content-Range"] = f"bytes {offset}-{min(end, len(data)) - 1}/{len(data)}"
        return response


@pytest.fixture
def cdn(runtime, monkeypatch):
    cdn = _Cdn({"song": os.urandom(3 * 1024 * 1024)})
    _patch_upstream(monkeypatch, cdn.get)
    monkeypatch.setattr(preview_cache.time, "sleep", lambda seconds: None)
    yield cdn
    assert not cdn.throttled


def _signed(song="song", query="", **values):
    from shared.media.stream_resolution import resolved_stream

    return resolved_stream(f"http://cdn.invalid/{song}?{query}", egress="direct", **values)


def test_a_dropped_connection_continues_where_it_stopped(cdn):
    cdn.drop_after = 700_000

    path, _ = preview_cache.ensure_cached(VID, _signed())

    assert path.read_bytes() == cdn.songs["song"]
    assert [offset for *_, offset in cdn.asked] == [0, 700_000]


def test_a_refusal_halfway_continues_as_another_visitor(cdn, monkeypatch):
    """The listener is already hearing the first MiB when a limited visitor is
    refused the second: the same bytes go on under the next URL."""
    from shared.downloader.youtube.visitors import pool

    verdicts = []
    monkeypatch.setattr(pool, "reject", lambda value, limited=False: verdicts.append(("reject", value, limited)))
    monkeypatch.setattr(pool, "confirm", lambda value: verdicts.append(("confirm", value)))
    encoding = "itag=140&lmt=1&clen=3145728"
    cdn.limited = {encoding}

    cached, stream = preview_cache.acquire_cached(
        VID, lambda _vid: _signed(query=encoding, visitor="limited"),
        refresh_resolver=lambda _vid: _signed(query=f"{encoding}&n=2", visitor="open"),
    )

    assert cached[0].read_bytes() == cdn.songs["song"]
    assert stream.visitor == "open"
    assert cdn.asked == [("song", encoding, 0), ("song", encoding, 1024 * 1024),
                         ("song", f"{encoding}&n=2", 1024 * 1024)]
    assert verdicts == [("reject", "limited", True), ("confirm", "open")]


def test_another_encoding_starts_over_unless_somebody_is_listening(cdn):
    cdn.songs["other"] = os.urandom(2 * 1024 * 1024)
    first, second = "itag=140&lmt=1&clen=3145728", "itag=251&lmt=9&clen=2097152"
    cdn.limited = {first}

    cached, _ = preview_cache.acquire_cached(
        VID, lambda _vid: _signed(query=first), refresh_resolver=lambda _vid: _signed("other", second))
    assert cached[0].read_bytes() == cdn.songs["other"]

    state = preview_cache._FillState("listening01")
    assert state.pin_source_layout()
    with pytest.raises(preview_cache.PreviewUpstreamRejected):
        preview_cache._fill(state, _signed(query=first), lambda _vid: _signed("other", second))
    assert preview_cache.get_cached("listening01") is None


def test_a_cdn_that_answers_another_range_is_not_believed(cdn, monkeypatch):
    cdn.drop_after = 100_000
    honest = cdn.get

    def confused(url, *, headers, **kwargs):
        return honest(url, headers={"Range": "bytes=0-10485759"} if cdn.asked else headers, **kwargs)

    _patch_upstream(monkeypatch, confused)
    with pytest.raises(preview_cache.PreviewTransferBroken):
        preview_cache.ensure_cached(VID, _signed())
    assert preview_cache.get_cached(VID) is None
    assert VID not in preview_cache._active_writers


def test_a_refused_song_rests_alone_and_a_refused_station_rests_whole(cdn):
    cdn.dead = {"dead"}
    for number in range(preview_cache._STATION_REFUSED_SONGS):
        assert preview_cache.upstream_backoff_remaining() == 0
        refreshes = []
        with pytest.raises(preview_cache.PreviewUpstreamRejected):
            preview_cache.acquire_cached(
                f"refusedSng{number}", lambda _vid: _signed(query="dead"),
                refresh_resolver=lambda vid: refreshes.append(vid) or _signed(query="dead"))
        assert len(refreshes) == preview_cache._URL_REFRESHES
        assert preview_cache.upstream_backoff_remaining(f"refusedSng{number}") > 0
    assert preview_cache.upstream_backoff_remaining("neverAsked1") > 0

    preview_cache.clear_upstream_backoff()
    assert preview_cache.ensure_cached(VID, _signed()) is not None


def test_an_ordinary_song_touches_the_disk_once(cdn, monkeypatch):
    seen = []
    write = preview_cache.CacheWriter.write

    def watched(self, chunk):
        write(self, chunk)
        seen.extend(path.name for path in preview_cache.preview_cache_dir().iterdir())

    monkeypatch.setattr(preview_cache.CacheWriter, "write", watched)
    assert preview_cache.ensure_cached(VID, _signed()) is not None
    assert seen == [], "nothing is written while the song is arriving"
    assert sorted(path.suffix for path in preview_cache.preview_cache_dir().iterdir()) == [".audio", ".json"]


@pytest.mark.parametrize("limit", [1024 * 1024, 16 * 1024 * 1024], ids=["on-disk", "in-memory"])
def test_a_reader_sees_every_byte_of_a_growing_file(cdn, monkeypatch, limit):
    monkeypatch.setattr(preview_cache, "_MEMORY_SPOOL_BYTES", limit)
    # The transfer runs on its own thread and may not finish before the reader joins.
    joined = threading.Event()

    def held(url, **kwargs):
        assert joined.wait(5)
        return cdn.get(url, **kwargs)

    _patch_upstream(monkeypatch, held)
    handle = preview_cache.start_progressive(VID, _signed(query="clen=3145728&dur=190"))
    assert handle.pin_source_layout()
    joined.set()
    assert b"".join(handle.iter_bytes()) == cdn.songs["song"]
    assert handle.state.done.wait(5)
    assert preview_cache.get_cached(VID)[0].read_bytes() == cdn.songs["song"]
    # The reader's bytes outlive the commit that renamed the file under it.
    assert handle.state.spool.read(1_000_000, 10) == cdn.songs["song"][1_000_000:1_000_010]


def test_a_decoder_that_cannot_say_does_not_cost_the_listener_the_song(cdn, monkeypatch):
    monkeypatch.setattr(preview_cache, "_preview_is_decodable", lambda path: None)
    assert preview_cache.ensure_cached(VID, _signed()) is not None


def test_a_slow_ffmpeg_says_nothing(runtime, monkeypatch, tmp_path):
    def slow(*args, **kwargs):
        raise subprocess.TimeoutExpired("ffmpeg", 15)

    monkeypatch.setattr(preview_cache.subprocess, "run", slow)
    assert preview_cache._preview_is_decodable(tmp_path / "song") is None


def test_listeners_overlap_and_speculation_waits_for_them(runtime, monkeypatch):
    entered, release = threading.Semaphore(0), threading.Event()
    active, most = [], []

    class _Held(_FakeResponse):
        def iter_content(self, chunk_size):
            active.append(1)
            most.append(len(active))
            entered.release()
            release.wait(5)
            active.pop()
            yield self._data

    _patch_upstream(monkeypatch, lambda url, **kwargs: _Held(b"x" * 1000))
    listening = [preview_cache.start_progressive(f"listener{n:03}", _signed()) for n in range(2)]
    assert entered.acquire(timeout=5) and entered.acquire(timeout=5)
    speculative = threading.Thread(target=preview_cache.ensure_cached, args=("speculate01", _signed()))
    speculative.start()
    assert not entered.acquire(timeout=0.2), "a prefetch does not compete with somebody listening"
    release.set()
    speculative.join(5)
    for handle in listening:
        assert handle.state.done.wait(5)
        handle.close()
    assert max(most) == 2


# ── A layout for each player ─────────────────────────────────────────────────


def test_a_player_that_needs_it_gets_a_flat_copy_beside_the_one_in_use(runtime):
    source = _seed_source_layout(runtime, idle_seconds=5)
    before, packets = source.read_bytes(), _packet_hashes(source)

    # Somebody mid-song has offsets into what they were served; nothing changes.
    assert preview_cache.get_cached(VID, flat=True)[0] == source
    flat, content_type = preview_cache.get_cached(VID, from_start=True, flat=True)

    assert content_type == "audio/mp4"
    assert flat != source and flat.read_bytes().count(b"moof") == 0
    assert _packet_hashes(flat) == packets
    assert source.read_bytes() == before
    assert preview_cache.get_cached(VID, flat=True)[0] == flat, "and it keeps it for the rest of the song"
    assert preview_cache.get_cached(VID)[0] == source


def test_the_copy_replaces_the_original_once_nobody_reads_it(runtime):
    source = _seed_source_layout(runtime, idle_seconds=5)
    preview_cache._write_meta(VID, {**preview_cache.cached_metadata(VID), "revision": "r1"})
    flat, _ = preview_cache.get_cached(VID, from_start=True, flat=True)
    content, name = flat.read_bytes(), preview_cache.content_revision(VID, flat)
    assert name != preview_cache.content_revision(VID, source)

    _age(source, preview_cache._SOURCE_FLATTEN_IDLE_SEC + 60)
    path, _ = preview_cache.get_cached(VID, from_start=True)

    assert path == source and path.read_bytes() == content
    assert not flat.exists()
    assert preview_cache.content_revision(VID, path) == name


def test_eviction_counts_and_removes_the_copy(runtime, monkeypatch):
    monkeypatch.setenv("SOUNDSIBLE_PREVIEW_CACHE_MB", "1")
    root = preview_cache.preview_cache_dir()
    root.mkdir(parents=True)
    for name, age in (("aaaaaaaaaa1", 100), ("aaaaaaaaaa2", 50)):
        for suffix in (preview_cache.AUDIO_SUFFIX, preview_cache.FLAT_SUFFIX):
            (root / f"{name}{suffix}").write_bytes(b"x" * 300 * 1024)
            _age(root / f"{name}{suffix}", age)
    leftover = root / f".x.{preview_cache.TEMPORARY_SUFFIX}"
    leftover.write_bytes(b"x")
    _age(leftover, preview_cache.STALE_PART_SEC + 60)

    preview_cache.enforce_cache_limit()

    assert sorted(path.name for path in root.iterdir()) == ["aaaaaaaaaa2.audio", "aaaaaaaaaa2.flat"]


# ── The loop every listener shares ───────────────────────────────────────────


def test_a_slow_disk_does_not_stop_the_loop(tmp_path):
    """Under gevent, with every write to the cache taking 0.3 s."""
    script = tmp_path / "check.py"
    script.write_text(textwrap.dedent(f"""
        import sys
        sys.path.insert(0, {str(Path(__file__).resolve().parents[1])!r})
        from shared.cooperative import flush_writes, patch_process
        patch_process()
        import gevent, os, time
        from gevent import monkey
        from types import SimpleNamespace
        from shared.media import preview_cache

        slow = monkey.get_original("time", "sleep")
        publish, enforce = preview_cache.CacheWriter._publish, preview_cache.enforce_cache_limit

        def slow_publish(self, *args):
            slow(0.3)
            publish(self, *args)

        def slow_enforce():
            slow(0.3)
            enforce()

        preview_cache.CacheWriter._publish = slow_publish
        preview_cache.enforce_cache_limit = slow_enforce
        preview_cache._preview_is_decodable = lambda path: True
        body = os.urandom(100_000)

        class Response(SimpleNamespace):
            def __enter__(self): return self
            def __exit__(self, *args): return False
            def raise_for_status(self): pass
            def iter_content(self, chunk_size): yield body

        preview_cache.upstream_session = lambda: SimpleNamespace(
            get=lambda url, **kw: Response(status_code=200, headers={{"Content-Length": "100000", "Content-Type": "audio/webm"}}))

        worst, last, running = 0.0, time.perf_counter(), True
        def tick():
            global worst, last
            while running:
                gevent.sleep(0.005)
                now = time.perf_counter()
                worst, last = max(worst, now - last), now
        ticker = gevent.spawn(tick)
        gevent.sleep(0.05); worst = 0.0
        cached = preview_cache.ensure_cached({VID!r}, "http://cdn.invalid/song")
        assert cached[0].read_bytes() == body
        flush_writes()
        running = False; ticker.join()
        print(round(worst * 1000))
    """))
    environment = {**os.environ, "SOUNDSIBLE_CACHE_DIR": str(tmp_path / "cache"),
                   "SOUNDSIBLE_CONFIG_DIR": str(tmp_path / "cfg"), "SOUNDSIBLE_DATA_DIR": str(tmp_path / "data"),
                   "SOUNDSIBLE_LOG_DIR": str(tmp_path / "logs")}
    result = subprocess.run([sys.executable, str(script)], capture_output=True, text=True, timeout=60, env=environment)
    assert result.returncode == 0, result.stderr
    assert int(result.stdout.split()[-1]) < 200, "the loop waited for the disk"


# ── What a review found by breaking it ───────────────────────────────────────


def test_a_long_song_is_asked_for_in_parts_the_cdn_sends_at_full_speed(cdn, monkeypatch, caplog):
    """An hour of music asked for at once arrives at 33 KB/s. Parts of up to
    10 MiB of the same file arrive at 13 MB/s and more."""
    assert preview_cache.UPSTREAM_RANGE_BYTES == 10 * 1024 * 1024
    monkeypatch.setattr(preview_cache, "UPSTREAM_RANGE_BYTES", 1024 * 1024)
    cdn.songs["song"] += b"the end"
    with caplog.at_level("INFO", logger=preview_cache.__name__):
        path, _ = preview_cache.ensure_cached(VID, _signed())

    assert path.read_bytes() == cdn.songs["song"]
    assert [offset for *_, offset in cdn.asked] == [0, 1 << 20, 2 << 20, 3 << 20]
    assert "stopped at" not in caplog.text, "a part that ended where it should is not a fault"


def test_a_part_that_does_not_say_which_part_it_is_is_not_the_song(runtime, monkeypatch):
    monkeypatch.setattr(preview_cache.time, "sleep", lambda seconds: None)
    _patch_upstream(monkeypatch, lambda url, **_kw: _FakeResponse(b"x" * 1000, status_code=206))
    with pytest.raises(preview_cache.PreviewTransferBroken):
        preview_cache.ensure_cached(VID, _signed())
    assert preview_cache.get_cached(VID) is None


def test_a_song_that_ends_early_ends_the_connection(cdn):
    """Its length was promised. A player waits for the rest as long as the
    connection stays open, so stopping quietly left it waiting for good."""
    cdn.dead = {"clen=3145728&dur=190&second"}
    cdn.limited = {"clen=3145728&dur=190"}
    handle = preview_cache.start_progressive(
        VID, _signed(query="clen=3145728&dur=190"),
        refresh_resolver=lambda _vid: _signed(query="clen=3145728&dur=190&second"))
    assert handle.pin_source_layout()
    received = []
    with pytest.raises(ConnectionResetError):
        for chunk in handle.iter_bytes(0, 3145727):
            received.append(chunk)
    assert len(b"".join(received)) < 3145728


class _Trickle(_FakeResponse):
    """Sends a piece whenever it is let to."""

    def __init__(self, body, release, headers):
        super().__init__(body, "audio/webm", 206)
        self.headers.update(headers)
        self.release = release

    def iter_content(self, chunk_size):
        for start in range(0, len(self._data), chunk_size):
            if start:
                self.release.wait(5)
            yield self._data[start:start + chunk_size]


def test_seeking_right_after_leaving_does_not_join_the_fill_that_was_cancelled(cdn, monkeypatch):
    release, honest = threading.Event(), cdn.get

    def slow(url, *, headers, **kwargs):
        whole = honest(url, headers=headers, **kwargs)
        return _Trickle(whole._data, release, whole.headers)

    _patch_upstream(monkeypatch, slow)
    # At the speed of memory every transfer is about to finish, and would be let.
    monkeypatch.setattr(preview_cache, "_FINISH_ABANDONED_SEC", -1.0)
    signed = _signed(query="clen=3145728&dur=190")
    left = preview_cache.start_progressive(VID, signed)
    _eventually(lambda: left.state.downloaded_bytes)
    left.close()
    assert left.state.cancel.is_set() and not left.state.done.is_set()

    came_back = preview_cache.start_progressive(VID, signed)
    assert came_back.state is not left.state
    assert came_back.pin_source_layout()
    release.set()
    assert b"".join(came_back.iter_bytes(1_000_000, 3145727)) == cdn.songs["song"][1_000_000:]
    assert left.state.done.is_set()
    _eventually(lambda: not preview_cache._fills and not preview_cache._active_writers)


def _eventually(condition, seconds=5):
    deadline = time.monotonic() + seconds
    while not condition():
        assert time.monotonic() < deadline
        threading.Event().wait(0.005)  # `time.sleep` does nothing with the `cdn` fixture


def test_a_refused_listener_does_not_wait_behind_a_prefetch_that_moved_in(cdn, monkeypatch):
    """Finding another URL leaves the lane free for some seconds."""
    release, honest, order = threading.Event(), cdn.get, []
    cdn.songs["next"] = os.urandom(3 * 1024 * 1024)
    cdn.dead = {"refused"}

    def fetch(url, *, headers, **kwargs):
        order.append(url.rsplit("/", 1)[-1])
        whole = honest(url, headers=headers, **kwargs)
        return _Trickle(whole._data, release, whole.headers) if "next" in url else whole

    _patch_upstream(monkeypatch, fetch)
    cancelled, cancel = [], preview_cache._cancel_if_unread
    monkeypatch.setattr(preview_cache, "_cancel_if_unread",
                        lambda state: cancel(state) and not cancelled.append(state.video_id))
    prefetch = threading.Thread(target=lambda: _quietly(preview_cache.ensure_cached, "nextsong001", _signed("next")))

    def another(_vid):
        prefetch.start()
        _eventually(lambda: "next?" in order)
        return _signed(query="good")

    try:
        listening = preview_cache.start_progressive(VID, _signed(query="refused"), refresh_resolver=another)
        # The prefetch notices with its next piece, and sends nothing but that.
        _eventually(lambda: cancelled == ["nextsong001"])
        assert not listening.state.cancel.is_set()
        release.set()
        assert listening.wait_until_done(5)
        assert preview_cache.get_cached(VID)[0].read_bytes() == cdn.songs["song"]
        assert preview_cache.get_cached("nextsong001") is None
    finally:
        release.set()
        prefetch.join(5)


def _quietly(fn, *args):
    try:
        fn(*args)
    except preview_cache.PreviewFillCancelled:
        pass


def test_another_encoding_is_refused_from_the_first_byte_once_its_length_was_promised(cdn):
    first, second = "itag=140&lmt=1&clen=3145728", "itag=251&lmt=9&clen=2097152"
    cdn.dead = {first}
    state = preview_cache._FillState(VID)
    assert state.pin_source_layout() and state.spool is None
    with pytest.raises(preview_cache.PreviewUpstreamRejected):
        preview_cache._fill(state, _signed(query=first), lambda _vid: _signed("song", second))
    assert preview_cache.get_cached(VID) is None


def test_a_player_given_the_source_layout_keeps_it_back_to_the_beginning(runtime):
    source = _seed_source_layout(runtime, idle_seconds=5)
    preview_cache.keep_source_layout(VID)
    assert preview_cache.get_cached(VID, from_start=True, flat=True)[0] == source
    assert preview_cache.get_cached(VID, flat=True)[0] == source

    _age(source, preview_cache._SOURCE_FLATTEN_IDLE_SEC + 60)
    assert preview_cache.get_cached(VID, from_start=True, flat=True)[0].read_bytes().count(b"moof") == 0


@pytest.mark.parametrize("listening", [False, True])
def test_a_spooled_song_is_saved_where_open_files_cannot_be_renamed(cdn, monkeypatch, listening):
    """Windows: no rename or delete of a file that is open, and no `os.pread`."""
    monkeypatch.setattr(preview_cache, "_MEMORY_SPOOL_BYTES", 1024 * 1024)
    monkeypatch.delattr(preview_cache.os, "pread", raising=False)
    writers, make = [], preview_cache.CacheWriter.__init__
    replace, unlink = os.replace, Path.unlink

    def watched(self, *args):
        make(self, *args)
        writers.append(self)

    def closed(path):
        if any(str(path) == str(w._part) and w._fh is not None and not w._fh.closed for w in writers):
            raise PermissionError(13, "The process cannot access the file", str(path))

    monkeypatch.setattr(preview_cache.CacheWriter, "__init__", watched)
    monkeypatch.setattr(preview_cache.os, "replace", lambda a, b: (closed(a), replace(a, b))[1])
    monkeypatch.setattr(Path, "unlink", lambda self, **kw: (closed(self), unlink(self, **kw))[1])

    handle = preview_cache.start_progressive(VID, _signed(query="clen=3145728&dur=190"))
    if listening:
        assert handle.pin_source_layout()
        assert b"".join(handle.iter_bytes()) == cdn.songs["song"]
    assert handle.wait_until_done(5)
    assert preview_cache.get_cached(VID)[0].read_bytes() == cdn.songs["song"]
    assert not list(preview_cache.preview_cache_dir().glob("*.part"))


def test_nothing_is_left_behind_by_a_commit_that_fails(runtime, monkeypatch, tmp_path):
    source = tmp_path / "song.m4a"
    _fragmented_mp4(source)
    data = source.read_bytes()

    def full(*_args):
        raise OSError(28, "No space left on device")

    for failure in (full, lambda *_args: (_ for _ in ()).throw(KeyboardInterrupt())):
        monkeypatch.setattr(preview_cache.CacheWriter, "_publish", failure)
        writer = preview_cache.open_writer(VID, "audio/mp4", len(data))
        writer.write(data)
        try:
            assert writer.commit() is False
        except KeyboardInterrupt:
            pass
        assert not list(preview_cache.preview_cache_dir().iterdir())
        assert VID not in preview_cache._active_writers


def test_an_empty_cached_song_is_served_as_it_is(runtime):
    source = _seed_source_layout(runtime, idle_seconds=preview_cache._SOURCE_FLATTEN_IDLE_SEC + 60)
    source.write_bytes(b"")
    _age(source, preview_cache._SOURCE_FLATTEN_IDLE_SEC + 60)
    assert preview_cache.get_cached(VID, from_start=True)[0] == source


def test_a_decoder_is_asked_about_a_long_song_once_a_second(cdn, monkeypatch):
    asked = []
    monkeypatch.setattr(preview_cache, "_preview_is_decodable", lambda path: asked.append(path) or False)
    monkeypatch.setattr(preview_cache, "_MEMORY_SPOOL_BYTES", 1024)
    spool = preview_cache.open_writer(VID, "audio/mp4", 3 << 20)
    state = preview_cache._FillState(VID)
    state.total_bytes, state.duration_seconds = 3 << 20, 1.0
    state.downloaded_bytes = 3 << 20
    monkeypatch.setattr(state, "sustained_rate", lambda *_: 1e12)
    monkeypatch.setattr(preview_cache, "_PROGRESSIVE_MIN_BUFFER_SEC", 0.0)
    spool.write(b"x" * 4096)
    for _ in range(50):
        preview_cache._maybe_mark_streamable(state, spool)
    assert len(asked) == 1 and not state.streamable
    spool.abandon()


def test_a_failed_prefetch_does_not_write_the_signed_url_to_the_log(runtime, monkeypatch, caplog):
    def refuse(url, **_kw):
        raise preview_cache.requests.ConnectionError(f"Max retries exceeded with url: {url}")

    monkeypatch.setattr(preview_cache.time, "sleep", lambda seconds: None)
    _patch_upstream(monkeypatch, refuse)
    with caplog.at_level("INFO"):
        preview_cache.request_prefetch([VID], download=True, resolver=lambda _vid: _signed(query="sig=SECRET"))
        _eventually(lambda: "Prefetch failed" in caplog.text)
    assert "SECRET" not in caplog.text and "ConnectionError" in caplog.text
