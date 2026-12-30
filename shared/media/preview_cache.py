"""
Disk cache + background prefetch for preview audio streams.

Previews (tracks played before they are downloaded into the library) are
acquired from the YouTube CDN by `/api/preview/stream/<video_id>`. Two pieces
live here to make that path fast and deterministic:

- Single-flight acquisition: every caller for one video id joins one upstream
  transfer. It is held in memory while it arrives, so nothing between the click
  and the sound waits for a disk. A player that reads fragmented MP4 starts on
  the first fragment; the others get the whole file, rewritten flat. A transfer
  that is cut off or refused halfway continues where it stopped, on a new
  connection or a newly resolved URL. Browser ranges never reach the CDN.
- Prefetch worker: a single background thread that resolves stream URLs
  (and optionally downloads the whole file into the cache) for tracks the
  user is *about* to play — next in queue, top search results — so a click
  finds the song already on disk.

The cache is size-capped LRU by mtime (committed files are touched on read).
``SOUNDSIBLE_PREVIEW_CACHE_MB`` overrides the cap; ``0`` disables disk
caching entirely (prefetch then only warms the stream-URL cache).
"""

from __future__ import annotations

import errno
import json
import logging
import math
import mmap
import os
import queue
import re
import subprocess
import threading
import time
import uuid
from contextlib import contextmanager
from dataclasses import dataclass
from pathlib import Path
from typing import Callable, Iterable, Optional, Union
from urllib.parse import parse_qs, urlparse

import requests

from shared.cooperative import native_lock, off_loop, write_behind
from shared.runtime import get_cache_dir
from shared.media.fragmented_mp4 import UnexpectedLayout, flatten, playable_prefix
from shared.media.stream_resolution import ResolvedStream, resolved_stream
from shared.identity.user_context import current_user_id, user_context

logger = logging.getLogger(__name__)

DEFAULT_CACHE_LIMIT_MB = 2048
AUDIO_SUFFIX = ".audio"
META_SUFFIX = ".meta.json"
PART_SUFFIX = ".part"
#: The flat copy of a file whose own layout a listener is still reading.
FLAT_SUFFIX = ".flat"
TEMPORARY_SUFFIX = ".tmp"
FLAT_MP4_LAYOUT = "flat_mp4_v1"
SOURCE_LAYOUT = "source_v1"
# Abandoned .part and .tmp files (a crash) older than this are swept.
STALE_PART_SEC = 3600
#: A transfer up to this size stays in memory until it is complete: a quarter of
#: an hour of the usual 128 kbps. Longer ones spool to disk.
_MEMORY_SPOOL_BYTES = 16 * 1024 * 1024

_writers_lock = threading.Lock()
_active_writers: set[str] = set()
_normalizers_lock = threading.Lock()
_normalizers: dict[str, threading.Lock] = {}


class PreviewUpstreamRejected(Exception):
    """The CDN refused a signed preview URL and it must be re-resolved."""

    def __init__(self, status_code: int):
        super().__init__(f"preview upstream returned HTTP {status_code}")
        self.status_code = status_code


class PreviewTransferBroken(Exception):
    """The CDN keeps answering with something that is not the rest of the song."""


class PreviewCutShort(ConnectionResetError):
    """A song ended after its length was promised to a player.

    The player waits for the bytes it was promised for as long as the connection
    stays open, so the connection has to end. As a reset, the server closes it
    without reporting a fault of its own; the player then asks again from where
    it got to.
    """

    def __init__(self, video_id: str, position: int):
        super().__init__(errno.ECONNRESET, f"{video_id} ended at byte {position}")


class PreviewFillCancelled(Exception):
    """An unobserved speculative/current fill yielded the one upstream lane."""


_PROGRESSIVE_FAST_COMPLETE_SEC = 5.0
# A file committed in its source layout is flattened only once nobody has read
# it for this long, so a listener still inside the song keeps the offsets they
# were served.
_SOURCE_FLATTEN_IDLE_SEC = 15 * 60
# Covers a commit's worst case: two decode checks (15 s each) around the
# flattening remux (30 s). A real song takes well under a second.
_COMMIT_WAIT_SEC = 60.0
_PROGRESSIVE_MIN_BUFFER_SEC = 6.0
_PROGRESSIVE_RATE_MARGIN = 1.25
#: A listener who left a transfer this close to its end lets it finish: skipping
#: back is common, and what is left costs less than starting again.
_FINISH_ABANDONED_SEC = 2.0
#: Tries in a row that may bring no new bytes before the transfer is given up.
_TRANSFER_RETRIES = 3
#: URLs asked for after the first is refused: one resolved as another visitor,
#: then one from yt-dlp (`preview_streams.refresher`).
_URL_REFRESHES = 2
#: The most bytes googlevideo sends at full speed for one request. Asked for more
#: than this at once, including by an open range, it answers at 33 KB/s: an hour
#: of music would take half an hour to arrive. yt-dlp downloads in the same steps.
UPSTREAM_RANGE_BYTES = 10 * 1024 * 1024
#: A visitor YouTube limits is served the first MiB of a song and no more.
_PROVES_VISITOR_BYTES = 1280 * 1024


class _FillState:
    """One upstream transfer and the growing local spool shared by its readers."""

    def __init__(self, video_id: str = ""):
        self.video_id = video_id
        self.done = threading.Event()
        self.condition = threading.Condition()
        self.error: BaseException | None = None
        self.cancel = threading.Event()
        self.started_at = time.monotonic()
        self.rate_samples: list[tuple[float, int]] = [(self.started_at, 0)]
        self.downloaded_bytes = 0
        self.total_bytes: int | None = None
        self.duration_seconds: float | None = None
        self.content_type = "audio/mpeg"
        self.stream: ResolvedStream | None = None
        self.spool: CacheWriter | None = None
        self.streamable = False
        self.next_prefix_check_at = 0.0
        self.progressive_requested = False
        self.readers = 0
        self.keep_warm = False
        # A progressive response computes its headers and offsets from the
        # source bytes, so once one has started the commit keeps that layout.
        # Once the commit has begun, no new progressive response may start:
        # it is served the committed file from disk instead.
        self.source_layout_pinned = False
        self.committing = False
        #: The cancelled fill of the same song this one has to outlast.
        self.after: _FillState | None = None

    def update(self, downloaded: int) -> None:
        with self.condition:
            self.downloaded_bytes = downloaded
            now = time.monotonic()
            self.rate_samples.append((now, downloaded))
            self.rate_samples = self.rate_samples[-32:]
            self.condition.notify_all()

    def start_transfer(self) -> None:
        with self.condition:
            self.started_at = time.monotonic()
            self.rate_samples = [(self.started_at, self.downloaded_bytes)]

    def sustained_rate(self, window_seconds: float = 5.0) -> float:
        """Bytes/sec actually sustained over the recent transfer window."""
        now = time.monotonic()
        with self.condition:
            samples = list(self.rate_samples)
            if len(samples) < 2:
                return 0.0
            cutoff = now - window_seconds
            before = [sample for sample in samples if sample[0] <= cutoff]
            started_at, started_bytes = before[-1] if before else samples[0]
            elapsed = now - started_at
            if elapsed <= 0:
                return 0.0
            return max(0.0, (self.downloaded_bytes - started_bytes) / elapsed)

    def pin_source_layout(self) -> bool:
        """Claim the source byte layout for a progressive reader.

        False once the commit has started: the finished file may be flattened,
        and the reader must wait for it instead.
        """
        with self.condition:
            if self.committing:
                return False
            self.source_layout_pinned = True
            return True

    def begin_again(self) -> bool:
        """Drop what arrived, unless somebody has already been given part of it."""
        with self.condition:
            if self.source_layout_pinned:
                return False
            if self.spool is not None:
                self.spool.restart()
            self.streamable = False
            self.downloaded_bytes, self.total_bytes = 0, None
            return True

    def begin_commit(self) -> bool:
        """Close progressive admission; True when the file may be flattened."""
        with self.condition:
            self.committing = True
            return not self.source_layout_pinned

    def seconds_left(self) -> float | None:
        """How long the rest should take at the current rate, if that is known."""
        rate, total = self.sustained_rate(), self.total_bytes
        return max(0.0, (total - self.downloaded_bytes) / rate) if total and rate > 0 else None

    def finish(self, error: BaseException | None = None) -> None:
        with self.condition:
            self.error = error
            self.done.set()
            self.condition.notify_all()

    def facts(self) -> dict[str, object]:
        total = self.total_bytes
        duration = self.duration_seconds
        progress = min(1.0, self.downloaded_bytes / total) if total else None
        buffered = None
        if total and duration and duration > 0:
            buffered = min(duration, self.downloaded_bytes * duration / total)
        eta = self.seconds_left()
        result: dict[str, object] = {"downloaded_bytes": self.downloaded_bytes}
        if total is not None:
            result["total_bytes"] = total
        if progress is not None:
            result["progress"] = round(progress, 4)
        if buffered is not None:
            result["buffered_seconds"] = round(buffered, 1)
        if eta is not None:
            result["eta_seconds"] = round(eta, 1)
        return result


_fills_lock = threading.Lock()
_fills: dict[str, _FillState] = {}


def _claim_fill(video_id: str) -> tuple[_FillState, bool]:
    """The fill to join and whether the caller has to run it. Under `_fills_lock`.

    A cancelled fill only has to notice; whoever comes back to the song in that
    moment gets a new one, which starts when the old one has let go of the file.
    """
    current = _fills.get(video_id)
    if current is not None and not current.cancel.is_set():
        return current, False
    state = _FillState(video_id)
    state.after = current
    _fills[video_id] = state
    return state, True


def _cancel_if_unread(state: _FillState) -> bool:
    """Cancel a fill nobody listens to, never one somebody is just joining."""
    with _fills_lock:
        if state.readers or state.done.is_set():
            return False
        state.cancel.set()
        return True


# Who may touch the CDN. Songs somebody is waiting to hear go first and may
# overlap, so two people in one house do not queue behind each other. Everything
# speculative runs alone, one file at a time, and only while nobody waits.
_PLAYBACK_LANES = 3
_upstream_gate = threading.Condition()
_upstream_waiters: list[tuple[int, _FillState]] = []
_upstream_ticket = 0
_upstream_active: list[_FillState] = []


def _queue_for_upstream(state: _FillState) -> None:
    """Take this fill's place in line for the lane, once.

    Separate from waiting for the lane so that `start_progressive` can do it
    on the caller's thread. A playback fill used to join the line only when
    its own thread first ran; a lane released before that went to whichever
    prefetch was already waiting, and the listener's track then waited for a
    whole speculative download.
    """
    global _upstream_ticket
    with _upstream_gate:
        if not any(waiting is state for _, waiting in _upstream_waiters):
            _upstream_ticket += 1
            _upstream_waiters.append((_upstream_ticket, state))


def _leave_upstream_queue(state: _FillState) -> None:
    """Give up a place that was never used, so it cannot block the lane."""
    with _upstream_gate:
        remaining = [item for item in _upstream_waiters if item[1] is not state]
        if len(remaining) != len(_upstream_waiters):
            _upstream_waiters[:] = remaining
            _upstream_gate.notify_all()


def _may_go_upstream(state: _FillState) -> bool:
    """Whether it is this fill's turn: listeners first, then arrival order."""
    first = min(_upstream_waiters, key=lambda item: (not item[1].progressive_requested, item[0]))[1]
    if first is not state:
        return False
    if not state.progressive_requested:
        return not _upstream_active
    return (len(_upstream_active) < _PLAYBACK_LANES
            and all(active.progressive_requested for active in _upstream_active))


def _clear_the_way(state: _FillState) -> None:
    """Stop what nobody listens to, so a listener does not wait behind it.

    Asked every time a listener's fill needs the lane: one that was refused
    leaves it to find another URL, and a prefetch may have moved in since.
    """
    with _upstream_gate:
        for active in _upstream_active:
            if active is not state:
                _cancel_if_unread(active)
        # A prefetch this listener has just joined moves up the line.
        _upstream_gate.notify_all()


@contextmanager
def _upstream_slot(state: _FillState):
    """Hold a place on the way to the CDN."""
    _queue_for_upstream(state)
    if state.progressive_requested:
        _clear_the_way(state)
    with _upstream_gate:
        try:
            while not _may_go_upstream(state):
                _upstream_gate.wait()
            _upstream_active.append(state)
        finally:
            _upstream_waiters[:] = [item for item in _upstream_waiters if item[1] is not state]
            _upstream_gate.notify_all()
    try:
        yield
    finally:
        with _upstream_gate:
            _upstream_active[:] = [active for active in _upstream_active if active is not state]
            _upstream_gate.notify_all()


# ── Upstream connection reuse ────────────────────────────────────────────────
# A browser plays audio by asking for ranges, not by asking for the file: one
# click can mean a dozen requests, and each one used to open its own TCP+TLS
# connection to googlevideo. Measured on a relayed station, that handshake costs
# ~330 ms every time; reused, the same range answers in ~90 ms. Pooling here is
# the difference between a track that starts and one that stalls its way in.
#
# The pool is keyed by (proxy, host) inside urllib3, so relay and direct egress
# never share a connection — which matters, because a signed URL only works from
# the address that resolved it.
_session_lock = threading.Lock()
_session: Optional[requests.Session] = None
#: Enough for several listeners plus prefetch without evicting live playback.
_POOL_MAXSIZE = 32

# A song refused under every URL it could be given rests briefly, and the others
# carry on: the usual cause, a visitor YouTube limits, is replaced long before
# that point. Several different songs refused in a row is the station being
# refused, and asking on behalf of every queued preview would only turn one
# outage into a request storm.
_SONG_BACKOFF_SEC = 10
_UPSTREAM_BACKOFF_SEC = 30
_STATION_REFUSED_SONGS = 3
_STATION_REFUSED_WINDOW_SEC = 60
_upstream_backoff_lock = threading.Lock()
_upstream_blocked_until = 0.0
_upstream_refusals: dict[str, float] = {}


def upstream_session() -> requests.Session:
    """The shared session every preview fetch goes through."""
    global _session
    if _session is None:
        from shared.downloader.youtube.innertube import new_session

        with _session_lock:
            if _session is None:
                _session = new_session(_POOL_MAXSIZE)
    return _session


def upstream_backoff_remaining(video_id: Optional[str] = None, *, now: Optional[float] = None) -> int:
    """Whole seconds before googlevideo may be asked again, for one song or any."""
    current = time.monotonic() if now is None else now
    with _upstream_backoff_lock:
        until = _upstream_blocked_until
        refused = _upstream_refusals.get(video_id) if video_id else None
    if refused is not None:
        until = max(until, refused + _SONG_BACKOFF_SEC)
    return max(0, math.ceil(until - current))


def open_upstream_backoff(video_id: str, status_code: int) -> int:
    """Rest a song that was refused under every URL; rest the station after a few."""
    global _upstream_blocked_until
    now = time.monotonic()
    with _upstream_backoff_lock:
        _upstream_refusals[video_id] = now
        for song, refused in list(_upstream_refusals.items()):
            if now - refused > _STATION_REFUSED_WINDOW_SEC:
                del _upstream_refusals[song]
        station = len(_upstream_refusals) >= _STATION_REFUSED_SONGS
        if station:
            _upstream_blocked_until = max(_upstream_blocked_until, now + _UPSTREAM_BACKOFF_SEC)
    remaining = upstream_backoff_remaining(video_id, now=now)
    logger.warning(
        "[PreviewCache] Every upstream URL for %s was refused (HTTP %s); pausing %s for %ss",
        video_id, status_code, "all preview fetches" if station else "this song", remaining,
    )
    return remaining


def clear_upstream_backoff() -> None:
    """A successful upstream response proves the station may fetch again."""
    global _upstream_blocked_until
    with _upstream_backoff_lock:
        _upstream_blocked_until = 0.0
        _upstream_refusals.clear()


def cache_limit_bytes() -> int:
    raw = os.getenv("SOUNDSIBLE_PREVIEW_CACHE_MB", "")
    try:
        mb = int(raw) if raw else DEFAULT_CACHE_LIMIT_MB
    except ValueError:
        mb = DEFAULT_CACHE_LIMIT_MB
    return max(0, mb) * 1024 * 1024


def preview_cache_dir() -> Path:
    return get_cache_dir() / "previews"


def _audio_path(video_id: str) -> Path:
    return preview_cache_dir() / f"{video_id}{AUDIO_SUFFIX}"


def _meta_path(video_id: str) -> Path:
    return preview_cache_dir() / f"{video_id}{META_SUFFIX}"


def _part_path(video_id: str) -> Path:
    return preview_cache_dir() / f"{video_id}{PART_SUFFIX}"


def _flat_path(video_id: str) -> Path:
    return preview_cache_dir() / f"{video_id}{FLAT_SUFFIX}"


def _temporary_path(video_id: str) -> Path:
    return preview_cache_dir() / f".{video_id}.{uuid.uuid4().hex}{TEMPORARY_SUFFIX}"


def _read_meta(video_id: str) -> dict:
    try:
        value = json.loads(_meta_path(video_id).read_text())
        return value if isinstance(value, dict) else {}
    except Exception:
        return {}


def _write_meta(video_id: str, value: dict) -> None:
    """Publish cache metadata atomically beside the already-atomic audio file."""
    path, temporary = _meta_path(video_id), _temporary_path(video_id)
    try:
        temporary.write_text(json.dumps(value, sort_keys=True))
        os.replace(temporary, path)
    finally:
        temporary.unlink(missing_ok=True)


def cached_metadata(video_id: str) -> dict:
    """Return observational metadata for a committed preview."""
    return _read_meta(video_id)


def _is_mp4(content_type: str) -> bool:
    return content_type.partition(";")[0].strip().lower() in {"audio/mp4", "video/mp4"}


def _normalizer_for(video_id: str) -> threading.Lock:
    with _normalizers_lock:
        return _normalizers.setdefault(video_id, threading.Lock())


def _remux_flat_mp4(source: Path, video_id: str) -> Optional[Path]:
    """Copy MP4 packets into one fast-start file without re-encoding audio."""
    try:
        return off_loop(_flatten_file, source, _temporary_path(video_id))
    except UnexpectedLayout as exc:
        logger.debug("[PreviewCache] %s needs ffmpeg to be flattened: %s", video_id, exc)
    except OSError as exc:
        logger.warning("[PreviewCache] Could not normalize %s: %s", video_id, exc)
        return None
    return _ffmpeg_flat_mp4(source, video_id)


def _flatten_file(source: Path, output: Path) -> Path:
    if source.stat().st_size == 0:
        raise UnexpectedLayout("the file is empty")
    with open(source, "rb") as stream, mmap.mmap(stream.fileno(), 0, access=mmap.ACCESS_READ) as mapped:
        with memoryview(mapped) as data:
            return _write_flat(data, output)


def _write_flat(data: memoryview, output: Path) -> Path:
    start, spans = flatten(data)
    try:
        with open(output, "wb") as stream:
            stream.write(start)
            for begin, end in spans:
                stream.write(data[begin:end])
        return output
    except BaseException:
        output.unlink(missing_ok=True)
        raise


def _ffmpeg_flat_mp4(source: Path, video_id: str) -> Optional[Path]:
    from shared.media.ffmpeg_runtime import ffmpeg_executable

    output = _temporary_path(video_id)
    try:
        result = subprocess.run(
            [
                ffmpeg_executable(),
                "-y", "-v", "error",
                "-i", str(source),
                "-map", "0:a:0",
                "-c", "copy",
                "-movflags", "+faststart",
                "-f", "mp4",
                str(output),
            ],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
            timeout=30,
            check=False,
        )
        if result.returncode != 0 or not output.is_file() or output.stat().st_size == 0:
            output.unlink(missing_ok=True)
            return None
        if not _preview_is_decodable(output):
            output.unlink(missing_ok=True)
            return None
        return output
    except (OSError, subprocess.TimeoutExpired) as exc:
        logger.warning("[PreviewCache] Could not normalize %s: %s", video_id, exc)
        output.unlink(missing_ok=True)
        return None


def _is_legacy_layout(meta: dict) -> bool:
    return meta.get("layout") not in {FLAT_MP4_LAYOUT, SOURCE_LAYOUT}


def _is_unflattened_source(meta: dict) -> bool:
    return meta.get("layout") == SOURCE_LAYOUT and not meta.get("flatten_failed")


def _flatten_cached_mp4(
    video_id: str,
    path: Path,
    content_type: str,
    eligible: Callable[[dict], bool],
) -> dict:
    """Flatten one cache entry once; concurrent readers share the result.

    A failed remux leaves the playable source in place and is not retried.
    """
    lock = _normalizer_for(video_id)
    with lock:
        meta = _read_meta(video_id)
        if not eligible(meta):
            return meta
        if not path.is_file():
            return meta
        beside = _flat_path(video_id)
        replacement = beside if beside.is_file() else _remux_flat_mp4(path, video_id)
        layout = SOURCE_LAYOUT
        if replacement is not None:
            # The copy beside it may be somebody's current song: same bytes,
            # same name for them.
            kept = content_revision(video_id, beside) if replacement == beside else None
            os.replace(replacement, path)
            layout = FLAT_MP4_LAYOUT
            meta["revision"] = kept or uuid.uuid4().hex
        meta.update({
            "content_type": content_type,
            "size": path.stat().st_size,
            "layout": layout,
        })
        if replacement is None:
            meta["flatten_failed"] = True
        _write_meta(video_id, meta)
        return meta


def _idle_for(path: Path, seconds: float) -> bool:
    try:
        return time.time() - path.stat().st_mtime >= seconds
    except OSError:
        return False


def get_cached(
    video_id: str, *, from_start: bool = False, flat: bool = False
) -> Optional[tuple[Path, str]]:
    """Return (path, content_type) for a fully cached preview, or None.

    ``from_start`` says the caller is about to read the file from byte 0, as a
    new playback does. Only such a reader may be handed a file whose layout
    changed since it was last served: anyone mid-song holds offsets into the
    old one.

    ``flat`` says the caller's player starts slowly on a fragmented file. When
    somebody else is still reading that layout, this caller gets a flat copy
    beside it, and keeps getting it for the rest of the song.

    Looking a file up is not using it, so this never touches it: prefetches,
    DJ analysis and status checks ask about a song all the time, and counting
    them as reads kept a fragmented file "in use" for ever — a song played
    after its prefetch was never idle long enough to be flattened. Whoever
    serves the bytes calls ``mark_served``.
    """
    path = _audio_path(video_id)
    if not path.is_file():
        return None
    content_type = "audio/mpeg"
    meta = _read_meta(video_id)
    if isinstance(meta.get("content_type"), str):
        content_type = meta["content_type"]
    if not _is_mp4(content_type):
        return path, content_type
    eligible = None
    if _is_legacy_layout(meta):
        eligible = _is_legacy_layout
    elif from_start and _is_unflattened_source(meta) and _idle_for(path, _SOURCE_FLATTEN_IDLE_SEC):
        # Kept in YouTube's fragmented layout because a listener was streaming
        # it while it downloaded. iOS reads such a file fragment by fragment
        # before it plays, so a new playback gets the flat file instead.
        eligible = _is_unflattened_source
    try:
        if eligible is not None:
            _flatten_cached_mp4(video_id, path, content_type, eligible)
        elif flat and _is_unflattened_source(meta) and not _keeps_source_layout(path):
            path = _flat_copy(video_id, path, build=from_start) or path
    except OSError as exc:
        # Cache layout is an optimisation. Serving the already validated
        # source file is safer than turning an atomic remux failure into an
        # unavailable track.
        logger.warning("[PreviewCache] MP4 normalization failed for %s: %s", video_id, exc)
    return path, content_type


#: Files that a player which is normally given flat ones is reading in their
#: source layout, because the song was slow to arrive.
_source_layout_kept: dict[str, None] = {}


def keep_source_layout(video_id: str) -> None:
    """Remember that such a player holds offsets into the source layout.

    From then on it gets that file, also when it goes back to the beginning:
    its next ranges do not say which of the two files they were counted in.
    """
    path = str(_audio_path(video_id))
    _source_layout_kept.pop(path, None)
    _source_layout_kept[path] = None
    while len(_source_layout_kept) > 256:
        _source_layout_kept.pop(next(iter(_source_layout_kept)), None)


def _keeps_source_layout(path: Path) -> bool:
    if str(path) not in _source_layout_kept:
        return False
    if _idle_for(path, _SOURCE_FLATTEN_IDLE_SEC):
        _source_layout_kept.pop(str(path), None)
        return False
    return True


def _flat_copy(video_id: str, source: Path, *, build: bool) -> Optional[Path]:
    """The flat file beside a fragmented one, written if a playback starts."""
    beside = _flat_path(video_id)
    if beside.is_file():
        return beside
    if not build:
        return None
    with _normalizer_for(video_id):
        if beside.is_file():
            return beside
        if not _is_unflattened_source(_read_meta(video_id)):
            return None  # another request has just replaced the file itself
        replacement = _remux_flat_mp4(source, video_id)
        if replacement is None:
            return None
        os.replace(replacement, beside)
        return beside


def mark_served(video_id: str) -> None:
    """Record that a listener has just been sent this preview's bytes.

    The file's modification time is both its LRU recency and the clock that
    decides when a source layout is idle enough to flatten — so only a reader
    who may hold offsets into the file moves it.
    """
    try:
        os.utime(_audio_path(video_id), None)
    except OSError:
        pass


def content_revision(video_id: str, path: Path) -> Optional[str]:
    """What names these exact bytes, for a validator; None for an old entry."""
    revision = _read_meta(video_id).get("revision")
    if not isinstance(revision, str) or not revision:
        return None
    return f"{revision}-flat" if path.name.endswith(FLAT_SUFFIX) else revision


class CacheWriter:
    """Sink for one preview's bytes; commit only when the file is complete.

    Exactly one writer may exist per video_id (enforced by `open_writer`).

    An ordinary song stays in memory until it is whole and is then written once,
    in the layout it will be served in. Only a transfer too long for that spools
    to disk. Readers follow it while it grows, through `read`, whichever it is.
    """

    def __init__(self, video_id: str, content_type: str, expected_size: Optional[int]):
        self.video_id = video_id
        self.content_type = content_type
        self.expected_size = expected_size
        self.size = 0
        self._part = _part_path(video_id)
        self._memory: Optional[bytearray] = bytearray()
        #: Guards `_memory` where threads are real; there, a reader's view of it
        #: stops it from growing. On the loop nothing here is interrupted.
        self._memory_guard = native_lock()
        #: The spool file. One handle for its writer and its readers, taken in
        #: turns under `_file_guard`, always on a native thread: Windows neither
        #: renames nor deletes a file while any other handle has it open.
        self._fh = None
        self._file_guard = native_lock()
        self._done = False
        if expected_size is not None and expected_size > _MEMORY_SPOOL_BYTES:
            self.spill()

    def write(self, chunk: bytes) -> None:
        if self._done:
            return
        if self._memory is not None and len(self._memory) + len(chunk) > _MEMORY_SPOOL_BYTES:
            self.spill()
        if self._memory is not None:
            with self._memory_guard:
                self._memory += chunk
        else:
            off_loop(self._append, chunk)
        self.size += len(chunk)

    def spill(self) -> Path:
        """Move what has arrived to disk, and what follows with it."""
        if self._memory is not None:
            # Unbuffered: every byte counted in `size` must be there for a reader.
            self._fh = off_loop(open, self._part, "w+b", buffering=0)
            off_loop(self._append, self._memory)
            self._memory = None
        return self._part

    def _append(self, data: Union[bytes, bytearray]) -> None:
        with self._file_guard, memoryview(data) as view:
            self._fh.seek(0, os.SEEK_END)
            written = 0
            while written < len(view):
                written += self._fh.write(view[written:])

    def _read_file(self, position: int, count: int) -> bytes:
        with self._file_guard:
            if self._fh is None or self._fh.closed:
                return b""
            self._fh.seek(position)
            return self._fh.read(count)

    def _drop_file(self) -> None:
        with self._file_guard:
            self._fh.close()
            self._part.unlink(missing_ok=True)

    def read(self, position: int, count: int) -> bytes:
        """Bytes that have already arrived. Valid after the commit too, for a
        reader who started before it: they are the ones it was promised."""
        memory = self._memory
        if memory is not None:
            with self._memory_guard, memoryview(memory) as view:
                return bytes(view[position:position + count])
        return off_loop(self._read_file, position, count)

    def starts_playing(self) -> Optional[bool]:
        """Whether what has arrived is enough for a player to start on.

        None is a no from a decoder, which costs a process to ask again."""
        if _is_mp4(self.content_type) and self._memory is not None:
            try:
                with memoryview(self._memory) as view:
                    return playable_prefix(view)
            except UnexpectedLayout:
                pass
        return _preview_is_decodable(self.spill()) or None

    def restart(self) -> None:
        """Forget everything: the next URL is for a different encoding."""
        self._discard()
        self._memory, self._fh, self.size = bytearray(), None, 0

    def commit(
        self,
        validator: Optional[Callable[[Path], Optional[bool]]] = None,
        *,
        normalize: bool = True,
    ) -> bool:
        if self._done:
            return False
        output = _temporary_path(self.video_id)
        staged: Optional[Path] = None
        kept = False
        try:
            if self.size == 0 or self.expected_size not in (None, self.size):
                logger.debug(
                    "[PreviewCache] %s incomplete (%d of %s bytes); discarding",
                    self.video_id, self.size, self.expected_size,
                )
                self._discard()
                return False
            staged, layout = self._stage(validator, normalize, output)
            if staged is None:
                logger.warning(
                    "[PreviewCache] %s is complete but not decodable; discarding",
                    self.video_id,
                )
                self._discard()
                return False
            target = _audio_path(self.video_id)
            off_loop(self._publish, staged, target, layout, not normalize)
            kept = True
        except OSError as e:
            logger.warning("[PreviewCache] Commit failed for %s: %s", self.video_id, e)
            self._discard()
            return False
        finally:
            if not kept:
                for leftover in {output, staged or output}:
                    leftover.unlink(missing_ok=True)
            self._done = True
            _release_writer(self.video_id)
        write_behind(enforce_cache_limit)
        # Every acquisition path (playback, web/native prefetch, DJ cohort)
        # publishes analysis as soon as complete validated bytes exist.
        from shared import product_hooks

        product_hooks.preview_ready(self.video_id, target)
        return True

    def _stage(
        self, validator: Optional[Callable[[Path], Optional[bool]]], normalize: bool, output: Path
    ) -> tuple[Optional[Path], str]:
        """The finished file under a temporary name, and its layout; or no file
        when these bytes are not audio."""
        mp4 = _is_mp4(self.content_type)
        if mp4 and self._memory is not None:
            try:
                return off_loop(self._stage_mp4, normalize, output), FLAT_MP4_LAYOUT if normalize else SOURCE_LAYOUT
            except UnexpectedLayout as exc:
                logger.debug("[PreviewCache] %s needs ffmpeg: %s", self.video_id, exc)
        part = self.spill()
        # Only a decoder that says no counts. One that ran out of time, or is
        # not installed, says nothing about a file whose every byte arrived.
        if validator is not None and validator(part) is False:
            return None, SOURCE_LAYOUT
        if mp4 and normalize:
            flat = _remux_flat_mp4(part, self.video_id)
            if flat is not None:
                return flat, FLAT_MP4_LAYOUT
        return part, SOURCE_LAYOUT

    def _stage_mp4(self, normalize: bool, output: Path) -> Path:
        """Prove the fragments complete and write them, flat unless a listener
        is already reading them as they came."""
        with memoryview(self._memory) as data:
            if normalize:
                return _write_flat(data, output)
            flatten(data)
            output.write_bytes(data)
        return output

    def _publish(self, staged: Path, target: Path, layout: str, followed: bool) -> None:
        _write_meta(self.video_id, {
            "content_type": self.content_type,
            "size": staged.stat().st_size,
            "layout": layout,
            "revision": uuid.uuid4().hex,
        })
        _flat_path(self.video_id).unlink(missing_ok=True)
        with self._file_guard:
            spooled = self._fh is not None
            if spooled:
                self._fh.close()
            os.replace(staged, target)
            if spooled and staged != self._part:
                self._part.unlink(missing_ok=True)
            elif spooled and followed:
                self._fh = open(target, "rb", buffering=0)  # for whoever is still listening

    def _discard(self) -> None:
        if self._fh is not None:
            off_loop(self._drop_file)

    def abandon(self) -> None:
        if self._done:
            return
        self._done = True
        try:
            self._discard()
        except OSError:
            pass
        finally:
            _release_writer(self.video_id)


def _release_writer(video_id: str) -> None:
    with _writers_lock:
        _active_writers.discard(video_id)


def open_writer(video_id: str, content_type: str, expected_size: Optional[int]) -> Optional[CacheWriter]:
    """Claim the (single) cache writer for a video id, or None.

    None when caching is disabled, the file would exceed a sane share of the
    cache, another writer is active, or the file is already cached.
    """
    limit = cache_limit_bytes()
    if limit <= 0:
        return None
    if expected_size is not None and expected_size > limit // 4:
        return None
    if _audio_path(video_id).is_file():
        return None
    with _writers_lock:
        if video_id in _active_writers:
            return None
        _active_writers.add(video_id)
    try:
        preview_cache_dir().mkdir(parents=True, exist_ok=True)
        return CacheWriter(video_id, content_type, expected_size)
    except OSError as e:
        logger.warning("[PreviewCache] Cannot open writer for %s: %s", video_id, e)
        _release_writer(video_id)
        return None


def enforce_cache_limit() -> None:
    """Evict oldest committed files until the cache fits, sweep stale leftovers.

    Runs on the deferred-write thread: it looks at every file in the folder.
    """
    limit = cache_limit_bytes()
    root = preview_cache_dir()
    now = time.time()
    entries: list[tuple[float, int, str]] = []
    beside: dict[str, int] = {}
    total = 0
    try:
        with os.scandir(root) as listing:
            for entry in listing:
                try:
                    st = entry.stat()
                except OSError:
                    continue
                name = entry.name
                if name.endswith((PART_SUFFIX, TEMPORARY_SUFFIX)):
                    # No lock: this is not the loop's thread, and one lookup in
                    # a set is atomic.
                    in_flight = name[: -len(PART_SUFFIX)] in _active_writers
                    if not in_flight and now - st.st_mtime > STALE_PART_SEC:
                        Path(entry.path).unlink(missing_ok=True)
                elif name.endswith(FLAT_SUFFIX):
                    beside[name[: -len(FLAT_SUFFIX)]] = st.st_size
                    total += st.st_size
                elif name.endswith(AUDIO_SUFFIX):
                    entries.append((st.st_mtime, st.st_size, name[: -len(AUDIO_SUFFIX)]))
                    total += st.st_size
    except OSError:
        return
    if total <= limit:
        return
    for _, size, video_id in sorted(entries):
        for path in (_audio_path(video_id), _flat_path(video_id), _meta_path(video_id)):
            path.unlink(missing_ok=True)
        total -= size + beside.get(video_id, 0)
        logger.debug("[PreviewCache] Evicted %s (%d bytes)", video_id, size)
        if total <= limit:
            break


# ── Prefetch worker ──────────────────────────────────────────────────────────
# Separate bounded lanes keep URL warming from waiting behind a full download.
# Active playback never enters either queue; it resolves synchronously and
# joins the same single-flight transfer if prefetch already owns the track.

_QUEUE_MAX = 32
ResolutionValue = Union[ResolvedStream, str, None]
Resolver = Callable[[str], ResolutionValue]
RefreshResolver = Callable[[str], ResolutionValue]
# The last field is the user who asked. Resolvers are the caller's code and may
# need that user's core (the downloader is built from it the first time), but a
# worker thread starts with nobody bound — so each job carries its requester.
PrefetchJob = tuple[str, Resolver, Optional[RefreshResolver], Optional[str]]
_resolve_queue: "queue.Queue[PrefetchJob]" = queue.Queue(maxsize=_QUEUE_MAX)
_download_queue: "queue.Queue[PrefetchJob]" = queue.Queue(maxsize=_QUEUE_MAX)
_pending_lock = threading.Lock()
_pending: set[tuple[str, bool]] = set()
_worker_started = threading.Event()


@dataclass(frozen=True)
class PreparationStatus:
    state: str
    reason: str | None = None
    retry_after: int = 0
    progress_facts: dict[str, object] | None = None

    def as_dict(self) -> dict[str, object]:
        result: dict[str, object] = {"state": self.state}
        if self.reason:
            result["reason"] = self.reason
        if self.retry_after > 0:
            result["retry_after"] = self.retry_after
        if self.progress_facts:
            result.update(self.progress_facts)
        return result


_preparation_lock = threading.Lock()
# Failures are short-lived routing facts, not a permanent blacklist. A fresh
# prefetch after the retry window gets a clean attempt.
_preparation_failures: dict[str, tuple[float, str, int]] = {}
_PREPARATION_FAILURE_TTL_SEC = 300
_PREPARATION_FAILURE_MAX = 128


def _record_preparation_failure(video_id: str, reason: str, retry_after: int = 0) -> None:
    now = time.monotonic()
    with _preparation_lock:
        _preparation_failures[video_id] = (now, reason, max(0, retry_after))
        if len(_preparation_failures) > _PREPARATION_FAILURE_MAX:
            oldest = min(_preparation_failures, key=lambda item: _preparation_failures[item][0])
            _preparation_failures.pop(oldest, None)


def _clear_preparation_failure(video_id: str) -> None:
    with _preparation_lock:
        _preparation_failures.pop(video_id, None)


def preparation_status(video_id: str) -> PreparationStatus:
    """Return the truthful disk-readiness state for one preview.

    ``queued`` was previously the only observable answer and clients treated it
    as if bytes were ready. This deliberately distinguishes work accepted from
    a complete, range-seekable file.
    """
    if _audio_path(video_id).is_file():
        return PreparationStatus("ready")
    with _pending_lock:
        pending = (video_id, True) in _pending
    lane = _owned_lanes.get("preview-download")
    pending = pending or (lane is not None and lane.pending(video_id))
    if not pending:
        with _fills_lock:
            pending = video_id in _fills
    if pending:
        with _fills_lock:
            fill = _fills.get(video_id)
        if fill is not None:
            return PreparationStatus(
                "streamable" if fill.streamable else "pending",
                progress_facts=fill.facts(),
            )
        return PreparationStatus("pending")
    now = time.monotonic()
    with _preparation_lock:
        failed = _preparation_failures.get(video_id)
        if failed and now - failed[0] > _PREPARATION_FAILURE_TTL_SEC:
            _preparation_failures.pop(video_id, None)
            failed = None
    if failed:
        recorded_at, reason, original_retry = failed
        retry_after = max(0, math.ceil(original_retry - (now - recorded_at)))
        return PreparationStatus("unavailable", reason, retry_after)
    return PreparationStatus("cold")


def _coerce_resolution(value: ResolutionValue) -> Optional[ResolvedStream]:
    if isinstance(value, ResolvedStream):
        return value
    if isinstance(value, str) and value:
        proxy = os.getenv("SOUNDSIBLE_YT_PROXY", "").strip()
        return resolved_stream(
            value,
            egress="relay" if proxy else "direct",
            proxy_url=proxy or None,
        )
    return None


def _preview_is_decodable(path: Path) -> Optional[bool]:
    """Whether the bundled decoder reads audio here; None when it could not say."""
    from shared.media.ffmpeg_runtime import ffmpeg_executable

    try:
        result = subprocess.run(
            [
                ffmpeg_executable(),
                "-v", "error",
                "-i", str(path),
                "-map", "0:a:0",
                "-t", "1",
                "-f", "null",
                "-",
            ],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
            timeout=15,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        logger.warning("[PreviewCache] Could not validate %s: %s", path.name, exc)
        return None
    return result.returncode == 0


def _resolved_media_facts(stream: ResolvedStream) -> tuple[int | None, float | None, str | None]:
    """Read non-secret media facts embedded in a signed CDN URL."""
    try:
        values = parse_qs(urlparse(stream.url).query)
        raw_size = values.get("clen", [None])[0]
        raw_duration = values.get("dur", [None])[0]
        raw_mime = values.get("mime", [None])[0]
        size = int(raw_size) if raw_size and str(raw_size).isdigit() else None
        duration = float(raw_duration) if raw_duration is not None else None
        return size, duration if duration and duration > 0 else None, raw_mime
    except (TypeError, ValueError):
        return None, None, None


def _emit_fill_event(event: str, state: _FillState, **extra: object) -> None:
    """Local telemetry for acquisition lifecycle; signed URLs never enter it."""
    try:
        from shared.telemetry import emit

        emit("play-timing", {
            "event": event,
            "ts": int(time.time()),
            "track_id": state.video_id,
            **state.facts(),
            **extra,
        })
    except Exception:
        logger.debug("[PreviewCache] Could not emit %s", event, exc_info=True)


def _maybe_mark_streamable(state: _FillState, spool: CacheWriter) -> None:
    """Let players start once what has arrived plays, and the rest will keep up."""
    if state.streamable or time.monotonic() < state.next_prefix_check_at:
        return
    total = state.total_bytes
    duration = state.duration_seconds
    if not total or not duration or duration <= 0:
        return
    media_rate = total / duration
    if (state.downloaded_bytes / media_rate < _PROGRESSIVE_MIN_BUFFER_SEC
            or state.sustained_rate() < media_rate * _PROGRESSIVE_RATE_MARGIN):
        return
    playing = spool.starts_playing()
    if not playing:
        # Reading boxes costs nothing, so look again with the next chunk. Asking
        # a decoder is a process of its own.
        if playing is None:
            state.next_prefix_check_at = time.monotonic() + 1.0
        return
    with state.condition:
        state.streamable = True
        state.condition.notify_all()
    _emit_fill_event("preview_fill_streamable", state)


_CONTENT_RANGE = re.compile(r"bytes\s+(\d+)-\d+/(\d+)")


def _open_transfer(state: _FillState, response: requests.Response) -> Optional[CacheWriter]:
    """The spool this response continues, or starts. None when the file may not
    be cached or somebody else is writing it."""
    spool = state.spool
    offset = spool.size if spool else 0
    match = _CONTENT_RANGE.fullmatch((response.headers.get("Content-Range") or "").strip())
    if match:
        start, total = int(match.group(1)), int(match.group(2))
    elif response.status_code == 206:
        raise PreviewTransferBroken("got a part of the file without saying which")
    else:
        length = response.headers.get("Content-Length") or ""
        start, total = 0, int(length) if length.isdigit() else None
    if start != offset or (offset and total != spool.expected_size):
        raise PreviewTransferBroken(f"asked for the file from byte {offset} and got byte {start} of {total}")
    if offset:
        return spool
    state.content_type = response.headers.get("Content-Type") or "audio/mpeg"
    state.total_bytes = total or state.total_bytes
    if spool is not None:  # a first URL that gave nothing, or another encoding
        spool.content_type, spool.expected_size = state.content_type, total
        return spool
    state.spool = open_writer(state.video_id, state.content_type, total)
    return state.spool


def _transfer(state: _FillState, stream: ResolvedStream) -> bool:
    """Bring the rest of the file from one URL. False when there is nothing to
    do because it cannot be cached or somebody else is caching it."""
    from shared.downloader.youtube.visitors import pool

    fruitless = 0
    while True:
        offset = state.spool.size if state.spool else 0
        wanted = offset + UPSTREAM_RANGE_BYTES
        trouble: Optional[requests.RequestException] = None
        try:
            with upstream_session().get(
                stream.url,
                stream=True,
                timeout=(5, 10),
                proxies=stream.requests_proxies(),
                headers={"Range": f"bytes={offset}-{wanted - 1}"},
            ) as response:
                if response.status_code in (403, 410):
                    pool.reject(stream.visitor, limited=True)
                    raise PreviewUpstreamRejected(response.status_code)
                response.raise_for_status()
                spool = _open_transfer(state, response)
                if spool is None:
                    return False
                state.start_transfer()
                for chunk in response.iter_content(chunk_size=65536):
                    if state.cancel.is_set():
                        raise PreviewFillCancelled()
                    if not chunk:
                        continue
                    before = spool.size - offset
                    spool.write(chunk)
                    if before < _PROVES_VISITOR_BYTES <= spool.size - offset:
                        pool.confirm(stream.visitor)
                    state.update(spool.size)
                    if state.progressive_requested:
                        _maybe_mark_streamable(state, spool)
                if spool.expected_size in (None, spool.size):
                    return True
                if spool.size == wanted:
                    fruitless = 0
                    continue
        except requests.RequestException as exc:
            trouble = exc
        gained = (state.spool.size if state.spool else 0) - offset
        fruitless = 0 if gained else fruitless + 1
        if fruitless >= _TRANSFER_RETRIES:
            raise trouble or PreviewTransferBroken("the CDN keeps ending the song early")
        logger.info(
            "[PreviewCache] Transfer of %s stopped at %d bytes (%s); continuing",
            state.video_id, offset + gained, type(trouble).__name__ if trouble else "ended early",
        )
        time.sleep(0.2 * fruitless)
        if state.cancel.is_set():
            raise PreviewFillCancelled()


def _same_encoding(one: ResolvedStream, other: ResolvedStream) -> bool:
    """Whether two URLs serve the same bytes: YouTube names the encoding, when
    it was made and its length in every one."""
    def identity(stream: ResolvedStream) -> tuple:
        values = parse_qs(urlparse(stream.url).query)
        return tuple(values.get(name, [None])[0] for name in ("itag", "lmt", "clen", "xtags"))

    named = identity(one)
    return None not in named[:3] and named == identity(other)


def _fill(
    state: _FillState,
    stream: ResolvedStream,
    refresh_resolver: Optional[RefreshResolver] = None,
) -> Optional[tuple[Path, str]]:
    """Download one complete preview; the caller owns the per-id fill slot.

    Continues across dropped connections and refused URLs, so a listener who is
    already hearing the beginning hears the rest.
    """
    video_id = state.video_id
    refreshes, started = 0, False
    if state.after is not None:
        state.after.done.wait()
        state.after = None
    try:
        while True:
            state.stream = stream
            url_size, url_duration, url_mime = _resolved_media_facts(stream)
            state.total_bytes = state.total_bytes or url_size
            state.duration_seconds = url_duration or state.duration_seconds
            if url_mime and state.spool is None:
                state.content_type = url_mime
            with _upstream_slot(state):
                # A different fill may have completed while this one waited for
                # its turn. Re-check both durable state and refusal state before
                # touching the network.
                cached = get_cached(video_id)
                if cached:
                    return cached
                if upstream_backoff_remaining(video_id) or state.cancel.is_set():
                    return None
                state.start_transfer()
                if not started:
                    started = True
                    _emit_fill_event("preview_fill_started", state, egress=stream.egress)
                try:
                    if not _transfer(state, stream):
                        return get_cached(video_id)
                    break
                except PreviewUpstreamRejected as exc:
                    refusal = exc
            # Outside the lane: resolving again may take yt-dlp some seconds.
            fresh = None
            if refresh_resolver is not None and refreshes < _URL_REFRESHES:
                refreshes += 1
                fresh = _coerce_resolution(refresh_resolver(video_id))
            if fresh is None:
                open_upstream_backoff(video_id, refusal.status_code)
                raise refusal
            if state.cancel.is_set():
                raise PreviewFillCancelled()
            # Before the first byte too: a player may have been given the length
            # and type the first URL named.
            if not _same_encoding(stream, fresh) and not state.begin_again():
                raise refusal
            stream = fresh
        # A listener who waited for the whole file never saw the source bytes,
        # so their song is flattened like any other.
        if not state.spool.commit(_preview_is_decodable, normalize=state.begin_commit()):
            return None
        state.total_bytes = state.spool.size
        clear_upstream_backoff()
        _emit_fill_event("preview_fill_completed", state, refreshes=refreshes)
        return get_cached(video_id)
    except PreviewFillCancelled:
        _emit_fill_event("preview_fill_cancelled", state)
        raise
    finally:
        if state.spool is not None:
            state.spool.abandon()  # nothing to do once it has been committed


def acquire_cached(
    video_id: str,
    resolver: Resolver,
    *,
    refresh_resolver: Optional[RefreshResolver] = None,
    keep_warm: bool = False,
) -> tuple[Optional[tuple[Path, str]], Optional[ResolvedStream]]:
    """Resolve and cache one preview, refreshing a URL the CDN refuses.

    Active playback and speculative prefetch must use this exact contract. A
    URL is only an acquisition hint; the committed, checked file is the evidence
    that a candidate is playable.
    """
    stream = _coerce_resolution(resolver(video_id))
    if stream is None:
        return None, None
    return _join_or_fill(video_id, stream, refresh_resolver=refresh_resolver, keep_warm=keep_warm)


def ensure_cached(
    video_id: str,
    stream: Union[ResolvedStream, str],
    *,
    wait_timeout: float = 95,
    keep_warm: bool = False,
) -> Optional[tuple[Path, str]]:
    """Return a complete local preview, joining an existing fill when needed."""
    resolved = _coerce_resolution(stream)
    if resolved is None:
        return get_cached(video_id)
    return _join_or_fill(video_id, resolved, wait_timeout=wait_timeout, keep_warm=keep_warm)[0]


def _join_or_fill(
    video_id: str,
    stream: ResolvedStream,
    *,
    refresh_resolver: Optional[RefreshResolver] = None,
    wait_timeout: float = 95,
    keep_warm: bool = False,
) -> tuple[Optional[tuple[Path, str]], ResolvedStream]:
    """The complete preview and the resolution that brought it.

    Browser range requests, the incoming DJ deck and background prefetch can
    arrive together. They must never become separate googlevideo transfers:
    the first caller owns the download and every other caller waits for that
    exact result.
    """
    cached = get_cached(video_id)
    if cached or cache_limit_bytes() <= 0:
        return cached, stream

    with _fills_lock:
        state, owner = _claim_fill(video_id)
        if keep_warm:
            state.keep_warm = True

    if not owner:
        from shared import work
        # A direct reader protects its transfer. A background job must never
        # attach an immortal reader interest to itself while awaiting a fill.
        interest = _playback_interest(video_id) if work.current_job() is None else None
        try:
            if not state.done.wait(wait_timeout):
                raise TimeoutError(f"preview cache fill timed out for {video_id}")
            if state.error is not None:
                raise state.error
            return get_cached(video_id), state.stream or stream
        finally:
            if interest is not None:
                interest.close()

    try:
        cached = _fill(state, stream, refresh_resolver)
        return cached, state.stream or stream
    except PreviewFillCancelled:
        state.finish()
        raise
    except BaseException as exc:
        state.finish(exc)
        _emit_fill_event("preview_fill_failed", state, error=type(exc).__name__)
        raise
    finally:
        if not state.done.is_set():
            state.finish()
        with _fills_lock:
            if _fills.get(video_id) is state:
                _fills.pop(video_id, None)


class ProgressiveHandle:
    """A browser's interest in one growing local preview spool."""

    def __init__(self, state: _FillState):
        self.state = state
        self._closed = False
        self._interest = _playback_interest(state.video_id)

    @property
    def content_type(self) -> str:
        return self.state.content_type

    @property
    def total_bytes(self) -> int | None:
        return self.state.total_bytes

    @property
    def egress(self) -> str:
        return self.state.stream.egress if self.state.stream else "direct"

    @property
    def done(self) -> bool:
        return self.state.done.is_set()

    def pin_source_layout(self) -> bool:
        return self.state.pin_source_layout()

    def wait_until_done(self, timeout: float = _COMMIT_WAIT_SEC) -> bool:
        return self.state.done.wait(timeout)

    def wait_for_fast_complete(self, timeout: float | None = None, *, early: bool = False) -> None:
        """Wait for the whole file, or, for a player that can use it, its start."""
        deadline = time.monotonic() + (_PROGRESSIVE_FAST_COMPLETE_SEC if timeout is None else timeout)
        with self.state.condition:
            while not self.state.done.is_set() and not (early and self.state.streamable):
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    break
                self.state.condition.wait(remaining)

    def iter_bytes(self, start: int = 0, end: int | None = None):
        """Yield only local bytes, waiting when the requested offset is future.

        Raises `PreviewCutShort` when they end before `end`.
        """
        position = max(0, start)
        state = self.state
        try:
            while end is None or position <= end:
                with state.condition:
                    # Do not expose an unproved prefix. A sustainable source
                    # flips streamable; a fast source reaches done first.
                    while not state.done.is_set() and (
                        not state.streamable or state.downloaded_bytes <= position
                    ):
                        state.condition.wait(1.0)
                    available = state.downloaded_bytes
                    if state.error is not None or state.spool is None or available <= position:
                        whole = state.error is None and state.spool is not None and not state.cancel.is_set()
                        if whole and end is None:
                            return  # a song whose length nobody knew has ended
                        logger.info("[PreviewCache] %s ended at byte %d while a player was reading it",
                                    state.video_id, position)
                        raise PreviewCutShort(state.video_id, position)
                count = min(65536, available - position)
                if end is not None:
                    count = min(count, end - position + 1)
                chunk = state.spool.read(position, count)
                if not chunk:
                    raise PreviewCutShort(state.video_id, position)
                position += len(chunk)
                yield chunk
        finally:
            self.close()

    def close(self) -> None:
        if self._closed:
            return
        self._closed = True
        self._interest.close()
        state = self.state
        # One step with joining (`start_progressive`): a player that seeks closes
        # one request and opens the next, and must not join a cancelled fill.
        with _fills_lock:
            state.readers = max(0, state.readers - 1)
            if state.readers or state.keep_warm or state.done.is_set():
                return
            left = state.seconds_left()
            if left is None or left > _FINISH_ABANDONED_SEC:
                state.cancel.set()


def start_progressive(
    video_id: str,
    stream: Union[ResolvedStream, str],
    *,
    refresh_resolver: Optional[RefreshResolver] = None,
) -> ProgressiveHandle:
    """Start/join a high-priority fill without doing network I/O in the route."""
    resolved = _coerce_resolution(stream)
    if resolved is None:
        raise ValueError("preview stream did not resolve")
    with _fills_lock:
        state, owner = _claim_fill(video_id)
        state.progressive_requested = True
        state.readers += 1

    # In line for the lane before anything can release it: the playback thread
    # below may not have run yet when the cancelled fill lets go.
    if owner:
        _queue_for_upstream(state)

    # A click cancels what nobody is listening to; it stops at its next chunk.
    _clear_the_way(state)

    if owner:
        # The fill thread starts with nobody bound; a refreshed URL is resolved
        # as the listener who started it, the same as the route's first one.
        requester = current_user_id()

        def refresh(vid: str) -> ResolutionValue:
            # This ephemeral playback thread must not pin a DB connection after
            # URL resolution.
            from shared import request_scope

            with request_scope.request_scope(), user_context(requester):
                return refresh_resolver(vid)

        def run() -> None:
            try:
                _fill(state, resolved, refresh if refresh_resolver is not None else None)
            except PreviewFillCancelled:
                state.finish()
            except BaseException as exc:
                state.finish(exc)
                _record_preparation_failure(video_id, "download_failed")
                _emit_fill_event("preview_fill_failed", state, error=type(exc).__name__)
            finally:
                # A fill that ended without asking for the lane (already
                # cached, unresolvable) still holds the place taken above.
                _leave_upstream_queue(state)
                if not state.done.is_set():
                    state.finish()
                with _fills_lock:
                    if _fills.get(video_id) is state:
                        _fills.pop(video_id, None)

        try:
            threading.Thread(
                target=run,
                name=f"preview-playback-{video_id}",
                daemon=True,
            ).start()
        except BaseException:
            _leave_upstream_queue(state)
            raise
    return ProgressiveHandle(state)


def cancel_progressive(video_id: str) -> bool:
    """Cancel a listener-started fill; committed cache files are untouched."""
    with _fills_lock:
        state = _fills.get(video_id)
    if state is None or not state.progressive_requested or state.done.is_set():
        return False
    state.keep_warm = False
    state.cancel.set()
    return True


def _download_to_cache(video_id: str, stream: Union[ResolvedStream, str]) -> None:
    """Compatibility wrapper used by the background download lane."""
    ensure_cached(video_id, stream)


def _run_prefetch_job(
    video_id: str,
    resolver: Resolver,
    refresh_resolver: Optional[RefreshResolver],
    *,
    download: bool,
) -> None:
    from shared import work
    work.check()
    # Complete bytes make a signed upstream URL unnecessary in either lane.
    if get_cached(video_id):
        return
    if not download:
        resolver(video_id)
        return
    if cache_limit_bytes() <= 0:
        _record_preparation_failure(video_id, "cache_disabled")
        return
    cached, stream = acquire_cached(
        video_id,
        resolver,
        refresh_resolver=refresh_resolver,
        keep_warm=True,
    )
    if cached:
        _clear_preparation_failure(video_id)
        return
    retry = upstream_backoff_remaining(video_id)
    _record_preparation_failure(
        video_id,
        "upstream_backoff" if retry else (
            "resolution_failed" if stream is None else "download_failed"
        ),
        retry,
    )


def _worker_loop(jobs: "queue.Queue[PrefetchJob]", *, download: bool) -> None:
    while True:
        video_id, resolver, refresh_resolver, requester = jobs.get()
        try:
            with user_context(requester):
                _run_prefetch_job(video_id, resolver, refresh_resolver, download=download)
        except PreviewUpstreamRejected as e:
            _record_preparation_failure(
                video_id,
                "upstream_rejected",
                upstream_backoff_remaining(video_id) or _SONG_BACKOFF_SEC,
            )
            logger.info("[PreviewCache] Prefetch rejected for %s: %s", video_id, e)
        except PreviewFillCancelled:
            # Preemption is scheduling, not evidence that the candidate is bad.
            _clear_preparation_failure(video_id)
            logger.info("[PreviewCache] Prefetch yielded to playback for %s", video_id)
        except Exception as e:
            if download:
                _record_preparation_failure(video_id, "download_failed")
            # The name only: a request error quotes the signed URL.
            logger.info("[PreviewCache] Prefetch failed for %s: %s", video_id, type(e).__name__)
        finally:
            with _pending_lock:
                _pending.discard((video_id, download))
            jobs.task_done()


# URL resolution is latency, so two may overlap. Full-file fills are bandwidth:
# serialising them keeps the current song, its incoming deck, and speculative
# cache work from all pulling complete files from googlevideo at once.
_RESOLVE_LANE_WORKERS = 2
_DOWNLOAD_LANE_WORKERS = 1
_resolve_threads: list[threading.Thread] = []
_download_threads: list[threading.Thread] = []


def _ensure_worker() -> None:
    with _pending_lock:
        _resolve_threads[:] = [t for t in _resolve_threads if t.is_alive()]
        _download_threads[:] = [t for t in _download_threads if t.is_alive()]
        for index in range(len(_resolve_threads), _RESOLVE_LANE_WORKERS):
            worker = threading.Thread(
                target=_worker_loop,
                args=(_resolve_queue,),
                kwargs={"download": False},
                name=f"preview-resolve-{index}",
                daemon=True,
            )
            worker.start()
            _resolve_threads.append(worker)
        for index in range(len(_download_threads), _DOWNLOAD_LANE_WORKERS):
            worker = threading.Thread(
                target=_worker_loop,
                args=(_download_queue,),
                kwargs={"download": True},
                name=f"preview-download-{index}",
                daemon=True,
            )
            worker.start()
            _download_threads.append(worker)
        _worker_started.set()


def worker_stats() -> dict[str, int]:
    with _pending_lock:
        return {
            "resolve_alive": sum(1 for t in _resolve_threads if t.is_alive()),
            "download_alive": sum(1 for t in _download_threads if t.is_alive()),
            "started": int(_worker_started.is_set()),
        }


def request_prefetch(
    video_ids: Iterable[str],
    *,
    download: bool,
    resolver: Resolver,
    refresh_resolver: Optional[RefreshResolver] = None,
) -> list[str]:
    """Queue background prefetch jobs; returns the ids actually queued.

    Ids already queued/in-flight or (for downloads) already cached are
    skipped. Never blocks: when the queue is full the rest are dropped —
    prefetch is best-effort by design.
    """
    from shared import work
    demand = work.current()
    if demand is not None:
        return _request_owned_prefetch(video_ids, download, resolver, refresh_resolver, demand)
    _ensure_worker()
    queued: list[str] = []
    jobs = _download_queue if download else _resolve_queue
    requester = current_user_id()
    for video_id in video_ids:
        if get_cached(video_id):
            continue
        pending_key = (video_id, download)
        with _pending_lock:
            if pending_key in _pending:
                continue
            _pending.add(pending_key)
        if download:
            _clear_preparation_failure(video_id)
        try:
            jobs.put_nowait((video_id, resolver, refresh_resolver, requester))
            queued.append(video_id)
        except queue.Full:
            with _pending_lock:
                _pending.discard(pending_key)
            if download:
                _record_preparation_failure(video_id, "queue_full", 2)
            break
    return queued


_owned_lanes = {}


def _playback_interest(video_id):
    from shared import work
    interest = work.Owner((str(get_cache_dir()), current_user_id(), "reader-" + uuid.uuid4().hex), 0)
    interest.expires = math.inf  # the open reader, rather than a heartbeat, owns it
    lane = _owned_lanes.get("preview-download")
    if lane is not None:
        lane.interest(video_id, interest)
    return interest


def _request_owned_prefetch(video_ids, download, resolver, refresh_resolver, demand):
    from shared import work
    kind = "preview-download" if download else "preview-resolve"
    with _pending_lock:
        if kind not in _owned_lanes:
            _owned_lanes[kind] = work.Executor(kind, 1 if download else 2, _QUEUE_MAX)
        lane = _owned_lanes[kind]
    queued = []
    for video_id in video_ids:
        work.check()
        if get_cached(video_id):
            continue
        def run(vid=video_id):
            try:
                with work.cancelling(lambda: _cancel_unobserved_fill(vid)):
                    _run_prefetch_job(vid, resolver, refresh_resolver, download=download)
            except work.WorkCancelled:
                _clear_preparation_failure(vid)
                raise
            except Exception:
                if download:
                    _record_preparation_failure(vid, "download_failed")
                logger.debug("Owned preview preparation failed", exc_info=True)
        try:
            lane.submit(video_id, run, demand=demand)
            queued.append(video_id)
        except RuntimeError:
            break
    return queued


def _cancel_unobserved_fill(video_id):
    with _fills_lock:
        state = _fills.get(video_id)
    if state is not None and _cancel_if_unread(state):
        state.keep_warm = False
