"""The station's own MP4 flattener, held against ffmpeg's.

ffmpeg used to do this rewrite and still does it for any file this module does
not recognise, so "the same as ffmpeg, or refuse" is the whole contract.
"""

import json
import struct
import subprocess
from pathlib import Path

import pytest

from shared.media.ffmpeg_runtime import ffmpeg_executable
from shared.media.fragmented_mp4 import UnexpectedLayout, flatten, playable_prefix


def _ffmpeg(*args):
    subprocess.run([ffmpeg_executable(), "-y", "-v", "error", *map(str, args)], check=True)


def _probe(path: Path) -> dict:
    """Every packet with its time, length and hash, and what the header claims."""
    result = subprocess.run(
        [
            str(Path(ffmpeg_executable()).with_name("ffprobe")), "-v", "error", "-show_packets",
            "-show_entries", "packet=pts,dts,duration,size,flags,data_hash:"
                             "stream=codec_name,sample_rate,channels,duration_ts,start_time,nb_frames",
            "-show_data_hash", "md5", "-of", "json", str(path),
        ],
        check=True, capture_output=True, text=True,
    )
    found = json.loads(result.stdout)
    for packet in found["packets"]:
        packet.pop("side_data_list", None)
    return {"packets": found["packets"], "streams": found["streams"]}


@pytest.fixture(scope="module", params=[
    ("44100", "2", "+dash+frag_keyframe+empty_moov+default_base_moof"),
    ("48000", "1", "+frag_keyframe+empty_moov+default_base_moof"),
], ids=["dash-44k-stereo", "plain-48k-mono"])
def song(request, tmp_path_factory):
    rate, channels, flags = request.param
    path = tmp_path_factory.mktemp("mp4") / "song.mp4"
    _ffmpeg("-f", "lavfi", "-i", f"anoisesrc=r={rate}:d=23:a=0.3", "-ac", channels, "-c:a", "aac", "-b:a", "128k",
            "-movflags", flags, "-frag_duration", "5000000", "-f", "mp4", path)
    return path


def _flat(data: bytes) -> bytes:
    start, spans = flatten(memoryview(data))
    return b"".join([start, *(data[begin:end] for begin, end in spans)])


def _boxes(data: bytes):
    position = 0
    while position < len(data):
        size, kind = struct.unpack_from(">I4s", data, position)
        yield kind, position, position + size
        position += size


def test_the_result_is_what_ffmpeg_writes(song, tmp_path):
    ours, theirs = tmp_path / "ours.mp4", tmp_path / "theirs.mp4"
    ours.write_bytes(_flat(song.read_bytes()))
    _ffmpeg("-i", song, "-map", "0:a:0", "-c", "copy", "-movflags", "+faststart", "-f", "mp4", theirs)

    assert _probe(ours) == _probe(theirs)
    assert [kind for kind, *_ in _boxes(ours.read_bytes())] == [b"ftyp", b"moov", b"mdat"]


def test_seeking_lands_on_the_same_audio(song, tmp_path):
    """The index is what a player seeks by; decode from the middle and compare."""
    ours = tmp_path / "ours.mp4"
    ours.write_bytes(_flat(song.read_bytes()))

    def heard(path, second):
        return subprocess.run(
            [ffmpeg_executable(), "-v", "error", "-ss", str(second), "-i", str(path), "-t", "1", "-f", "md5", "-"],
            check=True, capture_output=True).stdout

    for second in (0, 7.3, 21.9):
        assert heard(ours, second) == heard(song, second)


def test_a_song_missing_anything_is_refused(song):
    data = song.read_bytes()
    boxes = list(_boxes(data))
    fragments = [(start, end) for kind, start, end in boxes if kind in (b"moof", b"mdat")]
    middle = fragments[2][0], fragments[3][1]
    damaged = {
        "cut mid-box": data[:len(data) // 2],
        "cut before its audio": data[:fragments[-1][0]],
        "a fragment short": data[:middle[0]] + data[middle[1]:],
        "one byte short": data[:-1],
        "audio only": data[fragments[0][0]:],
        "nothing": b"",
    }
    for what, broken in damaged.items():
        with pytest.raises(UnexpectedLayout):
            pytest.fail(f"accepted {what}: {len(_flat(broken))} bytes")


def test_files_it_was_not_made_for_go_to_ffmpeg(song, tmp_path):
    flat, video = tmp_path / "flat.mp4", tmp_path / "video.mp4"
    _ffmpeg("-i", song, "-c", "copy", "-movflags", "+faststart", "-f", "mp4", flat)
    _ffmpeg("-f", "lavfi", "-i", "testsrc=d=1:s=64x64:r=5", "-i", song, "-shortest", "-c:v", "mpeg4", "-c:a", "copy",
            "-movflags", "+frag_keyframe+empty_moov", "-f", "mp4", video)
    for data in (flat.read_bytes(), video.read_bytes(), b"<!DOCTYPE html>" * 100, b"\0" * 4096):
        with pytest.raises(UnexpectedLayout):
            _flat(data)


def test_a_player_may_start_exactly_when_the_first_fragment_is_whole(song):
    data = song.read_bytes()
    first = next(end for kind, _, end in _boxes(data) if kind == b"mdat")
    for size in (0, 4, 20, 700, first - 1):
        assert playable_prefix(memoryview(data)[:size]) is False
    assert playable_prefix(memoryview(data)[:first]) is True
    assert playable_prefix(memoryview(data)[:first + 1000]) is True


def test_a_prefix_that_can_never_play_says_so(song, tmp_path):
    flat = tmp_path / "flat.mp4"
    _ffmpeg("-i", song, "-c", "copy", "-movflags", "+faststart", "-f", "mp4", flat)
    for data in (flat.read_bytes(), b"<!DOCTYPE html><html><head>"):
        with pytest.raises(UnexpectedLayout):
            playable_prefix(memoryview(data))
