"""Reading and flattening the fragmented MP4 that YouTube serves its audio in.

A preview arrives as DASH audio: a small header, then a list of fragments of
about ten seconds, each with its own index. Chromium, Firefox and Android play
that as it is. Apple's player walks the fragments one request at a time before
it makes a sound, so the station stores previews flat: one index, then all the
audio.

ffmpeg can do that, and did. It costs a fork of the engine and 170 ms per song
on a desktop, more than fetching the song took. The rewrite needs no decoder:
the packets are copied, and the index ffmpeg writes is the fragments' indexes
put together. This module does exactly that, for exactly the shape YouTube
sends — one AAC track, contiguous fragments — and raises `UnexpectedLayout` for
anything else, which then goes to ffmpeg as before. Walking every box also
proves the file is whole, so it stands in for decoding it.

`tests/test_fragmented_mp4.py` compares the result with ffmpeg's, packet by
packet.
"""

from __future__ import annotations

import struct
from dataclasses import dataclass
from typing import Iterator, Optional

_HEADER = struct.Struct(">I4s")
_U32 = struct.Struct(">I")
_U64 = struct.Struct(">Q")

#: Boxes that may sit between fragments without meaning anything to a flat file.
_IGNORED = {b"sidx", b"styp", b"free", b"skip", b"emsg", b"prft", b"mfra"}


class UnexpectedLayout(ValueError):
    """Not the MP4 this module understands. ffmpeg may still read it."""


class _Truncated(UnexpectedLayout):
    """A box runs past the end of the data."""


def _boxes(data: memoryview, start: int, end: int) -> Iterator[tuple[bytes, int, int, int]]:
    """`(type, start, body start, end)` of each box in a range."""
    position = start
    while position < end:
        if end - position < 8:
            raise _Truncated("half a box header")
        size, kind = _HEADER.unpack_from(data, position)
        body = position + 8
        if size == 1:
            if end - position < 16:
                raise _Truncated("half a box header")
            size, body = _U64.unpack_from(data, body)[0], position + 16
        if size < body - position:
            raise UnexpectedLayout(f"box {kind!r} has no size")
        if position + size > end:
            raise _Truncated(f"box {kind!r} is cut short")
        yield kind, position, body, position + size
        position += size


def _children(data: memoryview, start: int, end: int) -> dict[bytes, tuple[int, int, int]]:
    """The boxes in a range by type; a repeated type is not a layout we know."""
    found: dict[bytes, tuple[int, int, int]] = {}
    for kind, position, body, stop in _boxes(data, start, end):
        if kind in found:
            raise UnexpectedLayout(f"more than one {kind!r}")
        found[kind] = (position, body, stop)
    return found


def _required(boxes: dict[bytes, tuple[int, int, int]], kind: bytes) -> tuple[int, int, int]:
    try:
        return boxes[kind]
    except KeyError:
        raise UnexpectedLayout(f"no {kind!r}") from None


def _box(kind: bytes, *parts: bytes) -> bytes:
    body = b"".join(parts)
    return _HEADER.pack(8 + len(body), kind) + body


def _table(kind: bytes, *parts: bytes) -> bytes:
    """A box with a zero version and flags, as every sample table has."""
    return _box(kind, b"\0\0\0\0", *parts)


@dataclass(frozen=True)
class _Track:
    """What the header says about the one audio track."""

    track_id: int
    movie_scale: int
    media_scale: int
    default_duration: int
    default_size: int
    mvhd: bytes
    tkhd: bytes
    mdhd: bytes
    hdlr: bytes
    smhd: bytes
    dinf: bytes
    stsd: bytes


def _scale(data: bytes) -> int:
    """The timescale in an `mvhd` or `mdhd` body, which both put in one place."""
    if data[8]:  # version 1 uses 64-bit times; YouTube has no reason to
        raise UnexpectedLayout("64-bit times")
    scale = _U32.unpack_from(data, 20)[0]
    if not scale:
        raise UnexpectedLayout("no timescale")
    return scale


def _track(data: memoryview, start: int, end: int) -> _Track:
    moov = _children(data, start, end)
    trak = _children(data, *_required(moov, b"trak")[1:])
    mdia = _children(data, *_required(trak, b"mdia")[1:])
    minf = _children(data, *_required(mdia, b"minf")[1:])
    stbl = _children(data, *_required(minf, b"stbl")[1:])
    trex = _required(_children(data, *_required(moov, b"mvex")[1:]), b"trex")

    def copy(boxes: dict[bytes, tuple[int, int, int]], kind: bytes) -> bytes:
        position, _, stop = _required(boxes, kind)
        return bytes(data[position:stop])

    hdlr, stsd = copy(mdia, b"hdlr"), copy(stbl, b"stsd")
    if hdlr[16:20] != b"soun":
        raise UnexpectedLayout("not an audio track")
    if _U32.unpack_from(stsd, 12)[0] != 1 or stsd[20:24] != b"mp4a":
        raise UnexpectedLayout("not one kind of AAC audio")
    mvhd, tkhd, mdhd = copy(moov, b"mvhd"), copy(trak, b"tkhd"), copy(mdia, b"mdhd")
    if tkhd[8] or trex[2] - trex[1] < 24:
        raise UnexpectedLayout("unknown track header")
    _, track_id, _, duration, size, _ = struct.unpack_from(">6I", data, trex[1])
    if _U32.unpack_from(tkhd, 20)[0] != track_id:
        raise UnexpectedLayout("defaults for another track")
    return _Track(
        track_id, _scale(mvhd), _scale(mdhd), duration, size,
        mvhd, tkhd, mdhd, hdlr, copy(minf, b"smhd"), copy(minf, b"dinf"), stsd,
    )


@dataclass(frozen=True)
class _Fragment:
    first_time: Optional[int]
    durations: list[tuple[int, int]]  # (samples, ticks each), runs of equal length
    sizes: bytes  # big-endian 32-bit, as the flat index stores them
    samples: int
    start: int  # of its audio, in the file
    length: int


def _fragment(data: memoryview, track: _Track, moof: int, body: int, end: int) -> _Fragment:
    traf = _children(data, *_required(_children(data, body, end), b"traf")[1:])
    _, position, stop = _required(traf, b"tfhd")
    flags, track_id = struct.unpack_from(">2I", data, position)
    position += 8
    if track_id != track.track_id or flags & 0x01:
        raise UnexpectedLayout("a fragment addressed in a way YouTube does not use")
    if flags & 0x02:
        position += 4
    duration, size = track.default_duration, track.default_size
    if flags & 0x08:
        duration = _U32.unpack_from(data, position)[0]
        position += 4
    if flags & 0x10:
        size = _U32.unpack_from(data, position)[0]
        position += 4
    if position > stop:
        raise UnexpectedLayout("short fragment header")

    first_time = None
    if b"tfdt" in traf:
        _, position, _ = traf[b"tfdt"]
        first_time = (_U64 if data[position] == 1 else _U32).unpack_from(data, position + 4)[0]

    _, position, stop = _required(traf, b"trun")
    flags, count = struct.unpack_from(">2I", data, position)
    flags &= 0xFFFFFF
    position += 8
    if not flags & 0x001 or flags & 0x800 or not count:
        raise UnexpectedLayout("a sample run YouTube does not use")
    start = moof + struct.unpack_from(">i", data, position)[0]
    position += 4
    if flags & 0x004:
        position += 4
    fields = [bit for bit in (0x100, 0x200, 0x400) if flags & bit]
    if position + 4 * len(fields) * count != stop:
        raise UnexpectedLayout("a sample run of the wrong length")
    values = struct.unpack_from(f">{len(fields) * count}I", data, position)
    if 0x200 in fields:
        column = values[fields.index(0x200)::len(fields)]
        length = sum(column)
        sizes = bytes(data[position:stop]) if len(fields) == 1 else struct.pack(f">{count}I", *column)
    else:
        length, sizes = size * count, _U32.pack(size) * count
    runs: list[tuple[int, int]] = []
    if 0x100 in fields:
        for ticks in values[fields.index(0x100)::len(fields)]:
            if runs and runs[-1][1] == ticks:
                runs[-1] = (runs[-1][0] + 1, ticks)
            else:
                runs.append((1, ticks))
    else:
        runs.append((count, duration))
    if any(ticks == 0 for _, ticks in runs):
        raise UnexpectedLayout("samples without a duration")
    return _Fragment(first_time, runs, sizes, count, start, length)


def playable_prefix(data: memoryview) -> bool:
    """Whether what has arrived so far already holds the header and one whole
    fragment, which is all a player needs to start. Raises `UnexpectedLayout`
    when no amount of further data will make it so."""
    track: Optional[_Track] = None
    fragment: Optional[_Fragment] = None
    try:
        for kind, position, body, end in _boxes(data, 0, len(data)):
            if position == 0 and kind != b"ftyp":
                raise UnexpectedLayout("not an MP4")
            if kind == b"moov":
                track = _track(data, body, end)
            elif kind == b"moof":
                if track is None:
                    raise UnexpectedLayout("a fragment before the header")
                fragment = _fragment(data, track, position, body, end)
            elif kind == b"mdat":
                if fragment is None:
                    raise UnexpectedLayout("already flat, or not indexed yet")
                return body <= fragment.start and fragment.start + fragment.length <= end
    except _Truncated:
        # Children are complete whenever their parent is, so this is the outer
        # walk reaching the end of what has been downloaded. Except for the
        # first box: a page of HTML also looks like a very long one.
        if len(data) >= 8 and bytes(data[4:8]) != b"ftyp":
            raise UnexpectedLayout("not an MP4") from None
    return False


def flatten(data: memoryview) -> tuple[bytes, list[tuple[int, int]]]:
    """The flat file's beginning, and the ranges of `data` that follow it.

    Raises `UnexpectedLayout` unless `data` is one complete song: every fragment
    present, in order, and holding exactly the audio its index describes.
    """
    track: Optional[_Track] = None
    fragments: list[_Fragment] = []
    pending: Optional[_Fragment] = None
    clock = 0
    for kind, position, body, end in _boxes(data, 0, len(data)):
        if kind == b"ftyp" and position == 0:
            continue
        if kind == b"moov" and track is None:
            track = _track(data, body, end)
        elif kind == b"moof" and track is not None and pending is None:
            pending = _fragment(data, track, position, body, end)
            if pending.first_time not in (None, clock):
                raise UnexpectedLayout("a gap between fragments")
            clock += sum(count * ticks for count, ticks in pending.durations)
        elif kind == b"mdat" and pending is not None:
            if pending.start != body or pending.start + pending.length != end:
                raise UnexpectedLayout("audio its index does not describe")
            fragments.append(pending)
            pending = None
        elif kind not in _IGNORED:
            raise UnexpectedLayout(f"{kind!r} out of place")
    if track is None or pending is not None or not fragments:
        raise UnexpectedLayout("no complete audio")

    index = _index(track, fragments, clock)
    # The index sits before the audio it points into, so its length has to be
    # known first; only the offsets inside it change afterwards.
    ftyp = _box(b"ftyp", b"isom", _U32.pack(0x200), b"isomiso2mp41")
    audio = sum(fragment.length for fragment in fragments)
    first = len(ftyp) + len(index(0)) + 8
    if first + audio >= 1 << 32:
        raise UnexpectedLayout("too long for 32-bit offsets")
    start = ftyp + index(first) + _HEADER.pack(8 + audio, b"mdat")
    return start, [(fragment.start, fragment.start + fragment.length) for fragment in fragments]


def _index(track: _Track, fragments: list[_Fragment], ticks: int):
    """A function from the first audio byte's offset to the flat `moov`."""
    # Rounded up, as ffmpeg does: the edit list would cut the last samples off.
    movie_ticks = -(-ticks * track.movie_scale // track.media_scale)
    if ticks >= 1 << 32 or movie_ticks >= 1 << 32:
        raise UnexpectedLayout("too long for 32-bit times")

    def timed(header: bytes, at: int, duration: int) -> bytes:
        return header[:at] + _U32.pack(duration) + header[at + 4:]

    runs: list[list[int]] = []
    for fragment in fragments:
        for count, length in fragment.durations:
            if runs and runs[-1][1] == length:
                runs[-1][0] += count
            else:
                runs.append([count, length])
    samples = sum(fragment.samples for fragment in fragments)
    # One chunk per fragment. A run of equal chunks is described once.
    chunks: list[tuple[int, int]] = []
    for number, fragment in enumerate(fragments, 1):
        if not chunks or chunks[-1][1] != fragment.samples:
            chunks.append((number, fragment.samples))
    tables = [
        track.stsd,
        _table(b"stts", _U32.pack(len(runs)), *(struct.pack(">2I", *run) for run in runs)),
        _table(b"stsc", _U32.pack(len(chunks)), *(struct.pack(">3I", *chunk, 1) for chunk in chunks)),
        _table(b"stsz", struct.pack(">2I", 0, samples), *(fragment.sizes for fragment in fragments)),
    ]
    # Every AAC frame needs the one before it to decode exactly. ffmpeg says so
    # too; a player that seeks uses it to start one frame early.
    roll = [
        _box(b"sgpd", b"\1\0\0\0", b"roll", struct.pack(">2Ih", 2, 1, -1)),
        _table(b"sbgp", b"roll", struct.pack(">3I", 1, samples, 1)),
    ]
    before = [
        timed(track.mvhd, 24, movie_ticks),
        timed(track.tkhd, 28, movie_ticks),
        _box(b"edts", _table(b"elst", struct.pack(">3I2H", 1, movie_ticks, 0, 1, 0))),
        timed(track.mdhd, 24, ticks),
    ]
    mvhd, tkhd, edts, mdhd = before

    def build(offset: int) -> bytes:
        offsets = []
        for fragment in fragments:
            offsets.append(_U32.pack(offset))
            offset += fragment.length
        stbl = _box(b"stbl", *tables, _table(b"stco", _U32.pack(len(offsets)), *offsets), *roll)
        minf = _box(b"minf", track.smhd, track.dinf, stbl)
        return _box(b"moov", mvhd, _box(b"trak", tkhd, edts, _box(b"mdia", mdhd, track.hdlr, minf)))

    return build
