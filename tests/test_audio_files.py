"""One reader and writer for audio files, tried on real files.

`shared.media.audio_files` replaced two `AudioProcessor`s: the folder scan's, which
filled gaps with "Unknown …", and the downloader's, which left them blank and
could only read MP3 and FLAC.
"""

import subprocess

import pytest

from shared.media.audio_files import AudioProcessor
from shared.media.ffmpeg_runtime import ffmpeg_executable


def _encode(path, *tags):
    metadata = [arg for tag in tags for arg in ("-metadata", tag)]
    subprocess.run(
        [ffmpeg_executable(), "-y", "-v", "error", "-f", "lavfi", "-i", "sine=frequency=440:duration=0.3",
         *metadata, str(path)],
        check=True,
    )
    return path


@pytest.mark.parametrize("suffix", [".mp3", ".flac", ".m4a", ".ogg"])
def test_every_scanned_format_reads_its_tags(tmp_path, suffix):
    path = _encode(tmp_path / f"song{suffix}", "title=A Song", "artist=An Artist", "album=An Album", "date=2001-05-01")

    tags = AudioProcessor.read_tags(str(path))

    assert (tags["title"], tags["artist"], tags["album"]) == ("A Song", "An Artist", "An Album")
    assert tags["year"] == 2001
    assert tags["format"] == suffix.lstrip(".")


def test_reading_leaves_gaps_blank_and_the_library_fills_them(tmp_path):
    path = _encode(tmp_path / "untagged.mp3")

    assert (AudioProcessor.read_tags(str(path))["title"], AudioProcessor.read_tags(str(path))["artist"]) == ("", "")
    metadata = AudioProcessor.extract_metadata(str(path))
    assert (metadata["title"], metadata["artist"], metadata["album"]) == ("untagged", "Unknown Artist", "Unknown Album")


def test_a_malformed_date_costs_only_the_year(tmp_path):
    # The scan's reader used to raise on int("May 2001") and throw away every
    # tag the file had.
    path = _encode(tmp_path / "odd.flac", "title=Kept", "date=sometime")

    tags = AudioProcessor.read_tags(str(path))

    assert tags["title"] == "Kept"
    assert tags["year"] is None


def test_audio_details_report_length_and_size(tmp_path):
    path = _encode(tmp_path / "song.mp3")

    duration, bitrate, size = AudioProcessor.audio_details(str(path))

    assert duration == 0  # 0.3 s rounds down
    assert bitrate > 0
    assert size == path.stat().st_size


RECORDING_MBID = "b1a9c0e9-d987-4042-ae91-78d6a3267d69"
WRITTEN = {
    "title": "Digital Love",
    "artist": "Daft Punk",
    "album": "Discovery",
    "album_artist": "Daft Punk",
    "year": 2001,
    "track_number": 3,
    "disc_number": 1,
    "disc_total": 2,
    "musicbrainz_id": RECORDING_MBID,
}


@pytest.mark.parametrize("suffix", [".m4a", ".ogg", ".opus", ".mp3", ".flac"])
def test_a_download_carries_its_record_in_every_stored_format(tmp_path, suffix):
    # Only MP3 and FLAC used to be written, while YouTube downloads are
    # mostly M4A: a rescan read back YouTube's tags, not the album the song
    # was saved from.
    path = _encode(tmp_path / f"song{suffix}", "title=Digital Love (Official Video)", "artist=Daft Punk - Topic")

    AudioProcessor.embed_metadata(str(path), WRITTEN)

    tags = AudioProcessor.read_tags(str(path))
    assert (tags["title"], tags["artist"], tags["album"], tags["album_artist"]) == (
        "Digital Love", "Daft Punk", "Discovery", "Daft Punk",
    )
    assert (tags["year"], tags["track_number"], tags["disc_number"], tags["disc_total"]) == (2001, 3, 1, 2)
    assert tags["musicbrainz_id"] == RECORDING_MBID


def test_an_m4a_cover_from_a_url_is_embedded(tmp_path, monkeypatch):
    import io

    from PIL import Image

    image = io.BytesIO()
    Image.new("RGB", (64, 64), (200, 30, 30)).save(image, "JPEG")
    monkeypatch.setattr("shared.media.artwork.download_image", lambda _url: image.getvalue())
    path = _encode(tmp_path / "song.m4a")

    AudioProcessor.embed_metadata(str(path), {"title": "Song"}, "https://example.invalid/cover.jpg")

    assert AudioProcessor.extract_cover_art(str(path))
    assert AudioProcessor.read_tags(str(path))["cover_art"] is True


@pytest.mark.parametrize("suffix", [".mp3", ".flac", ".m4a", ".ogg"])
def test_clearing_removes_a_records_tags_from_the_file(tmp_path, suffix):
    # A download filed under another record must not keep the upload's place.
    path = _encode(tmp_path / f"song{suffix}", "title=Song", "album=Single", "album_artist=Upload Artist",
                   "date=2014", "track=2", "disc=2")
    AudioProcessor.embed_metadata(str(path), {"title": "Song", "is_compilation": True})
    assert AudioProcessor.read_tags(str(path))["is_compilation"] is True

    AudioProcessor.embed_metadata(str(path), {"title": "Song", "album": "Album", "track_number": 1},
                                  clear=("album_artist", "year", "disc_number", "is_compilation"))

    tags = AudioProcessor.read_tags(str(path))
    assert (tags["album"], tags["track_number"]) == ("Album", 1)
    assert (tags["album_artist"], tags["year"], tags["disc_number"], tags["is_compilation"]) == (None, None, None, False)


@pytest.mark.parametrize("suffix", [".flac", ".ogg"])
def test_a_new_disc_number_does_not_keep_the_old_total(tmp_path, suffix):
    path = _encode(tmp_path / f"song{suffix}", "title=Song", "disc=2", "disctotal=3")
    assert AudioProcessor.read_tags(str(path))["disc_total"] == 3

    AudioProcessor.embed_metadata(str(path), {"title": "Song", "disc_number": 1}, clear=("disc_total",))

    tags = AudioProcessor.read_tags(str(path))
    assert (tags["disc_number"], tags["disc_total"]) == (1, None)


def test_read_tags_extracts_c4_classical_metadata_across_formats(tmp_path):
    from mutagen.flac import FLAC
    from mutagen.id3 import ID3, MVIN, MVNM, TCOM, TIT1, TPE3, TXXX
    from mutagen.mp4 import MP4, MP4FreeForm
    from mutagen.oggvorbis import OggVorbis

    mb_work_id = "d03bff61-26fc-301b-98ac-4d8e85771cbc"

    # MP3 (ID3v2.4 MVNM/MVIN/TCOM/TIT1/TPE3 + TXXX MusicBrainz Work Id)
    mp3_path = _encode(tmp_path / "classic.mp3", "title=I. Allegro con brio")
    id3 = ID3(str(mp3_path))
    id3.add(TCOM(encoding=3, text=["Ludwig van Beethoven"]))
    id3.add(TIT1(encoding=3, text=["Symphony No. 5 in C minor, Op. 67"]))
    id3.add(MVNM(encoding=3, text=["Allegro con brio"]))
    id3.add(MVIN(encoding=3, text=["1/4"]))
    id3.add(TPE3(encoding=3, text=["Carlos Kleiber"]))
    id3.add(TXXX(encoding=3, desc="MusicBrainz Work Id", text=[mb_work_id]))
    id3.save()

    mp3_tags = AudioProcessor.read_tags(str(mp3_path))
    assert mp3_tags["composer"] == "Ludwig van Beethoven"
    assert mp3_tags["work"] == "Symphony No. 5 in C minor, Op. 67"
    assert mp3_tags["movement_name"] == "Allegro con brio"
    assert (mp3_tags["movement_number"], mp3_tags["movement_total"]) == (1, 4)
    assert mp3_tags["conductor"] == "Carlos Kleiber"
    assert mp3_tags["work_mbid"] == mb_work_id

    # FLAC & Ogg Vorbis
    for ext, cls in ((".flac", FLAC), (".ogg", OggVorbis)):
        v_path = _encode(tmp_path / f"classic{ext}", "title=II. Andante con moto")
        audio = cls(str(v_path))
        audio["composer"] = ["Ludwig van Beethoven"]
        audio["work"] = ["Symphony No. 5 in C minor, Op. 67"]
        audio["movementname"] = ["Andante con moto"]
        audio["movement"] = ["2/4"]
        audio["conductor"] = ["Carlos Kleiber"]
        audio["musicbrainz_workid"] = [mb_work_id]
        audio.save()
        v_tags = AudioProcessor.read_tags(str(v_path))
        assert v_tags["composer"] == "Ludwig van Beethoven"
        assert v_tags["work"] == "Symphony No. 5 in C minor, Op. 67"
        assert v_tags["movement_name"] == "Andante con moto"
        assert (v_tags["movement_number"], v_tags["movement_total"]) == (2, 4)
        assert v_tags["conductor"] == "Carlos Kleiber"
        assert v_tags["work_mbid"] == mb_work_id

    # M4A (Apple MP4 classical atoms + iTunes freeform fallback)
    m4a_path = _encode(tmp_path / "classic.m4a", "title=III. Scherzo")
    mp4 = MP4(str(m4a_path))
    mp4["\xa9wrt"] = ["Ludwig van Beethoven"]
    mp4["\xa9wrk"] = ["Symphony No. 5 in C minor, Op. 67"]
    mp4["\xa9mvn"] = ["Scherzo. Allegro"]
    mp4["\xa9mvi"] = [3]
    mp4["\xa9mvc"] = [4]
    mp4["----:com.apple.iTunes:CONDUCTOR"] = [MP4FreeForm(b"Carlos Kleiber")]
    mp4["----:com.apple.iTunes:MusicBrainz Work Id"] = [MP4FreeForm(mb_work_id.encode("utf-8"))]
    mp4.save()
    m4a_tags = AudioProcessor.read_tags(str(m4a_path))
    assert m4a_tags["composer"] == "Ludwig van Beethoven"
    assert m4a_tags["work"] == "Symphony No. 5 in C minor, Op. 67"
    assert m4a_tags["movement_name"] == "Scherzo. Allegro"
    assert (m4a_tags["movement_number"], m4a_tags["movement_total"]) == (3, 4)
    assert m4a_tags["conductor"] == "Carlos Kleiber"
    assert m4a_tags["work_mbid"] == mb_work_id
