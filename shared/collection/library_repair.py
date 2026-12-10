"""What a stored file costs to deliver, and how to make it cost less.

A song acquired from YouTube is not always audio. When YouTube exposes no
audio-only stream, yt-dlp's fallback is a progressive format — 360p H.264 with
the AAC track muxed into it — and the engine stored what it was handed. Measured
on one real library: 95 of 95 MP4s carried a video stream, 1.4 GB of pictures
nobody can watch and every listener downloads. `--embed-thumbnail` then parks a
1280x720 PNG in the container header, where a decoder must read *all* of it
before the first audio sample: 1.32 MB of a 1.66 MB header on that track, and
587-773 KB at the median of the library.

Neither is audible. On a LAN neither is noticeable either. Away from it they are
most of the wait — at the 87 KB/s measured to one phone, a 1.66 MB header is
nineteen seconds of silence before a note.

This module names both and removes them without touching a single audio sample.
Dropping the video streams and rebuilding the header is a *remux*: `-c copy`
moves the same encoded frames into a new container, so the bytes that come out
are the bytes that went in. `repair_file` proves that on every file it touches,
by hashing the decoded audio before and after and refusing to replace anything
whose hash moved.
"""

from __future__ import annotations

import io
import json
import logging
import os
import shutil
import subprocess
import time
import tempfile
from dataclasses import dataclass, replace
from pathlib import Path
from typing import Any, Callable, Iterable, Optional

logger = logging.getLogger(__name__)

#: Codecs that are a *picture*, not a video track. A cover parked in a video
#: stream is still cover art, and dropping it is the cover policy's business
#: rather than the video policy's.
STILL_IMAGE_CODECS = frozenset({"png", "mjpeg", "bmp", "gif", "webp"})

#: Longest edge and byte ceiling for the artwork that stays inside the file.
#: The player renders covers at 320px (`player/cover_manager.py`), so 600 is
#: already generous; the ceiling is what stops a badly compressed image from
#: costing a megabyte at any resolution.
DEFAULT_COVER_MAX_EDGE = 600
DEFAULT_COVER_MAX_BYTES = 150 * 1024

#: Containers whose header can be rebuilt safely. Anything else is left alone:
#: a format we cannot remux losslessly is a format we do not touch.
REMUXABLE = {".mp4": ".m4a", ".m4a": ".m4a", ".flac": ".flac", ".mp3": ".mp3"}

#: Codecs that store every sample. YouTube never serves one, so a song that came
#: from YouTube and is stored as one was decoded from a lossy stream and written
#: back out losslessly: the same sound at up to twelve times the size.
LOSSLESS_CODECS = frozenset({
    "flac", "alac", "wavpack", "pcm_s16le", "pcm_s24le", "pcm_s32le", "pcm_f32le",
    "pcm_s16be", "pcm_s24be", "pcm_s32be",
})

#: How far a fresh download may drift from the stored file and still be the
#: same recording. Same video id, so this only catches a re-edited upload.
RESTORE_DURATION_TOLERANCE_SEC = 3.0

#: Below this a YouTube download is one of the low tiers (itag 139 is 49k AAC,
#: 249/250 are 54-72k Opus), taken when the client asked could not see the
#: 130k stream. Worth fetching again.
LOW_BITRATE_KBPS = 100

#: A lossy replacement must beat what is stored by this much to be worth a new
#: id; a few kbps either way is the same stream measured twice.
MIN_BITRATE_GAIN = 1.25


@dataclass(frozen=True)
class FileShape:
    """What a file will cost a listener before its first sample plays."""

    path: str
    size_bytes: int
    #: Real video, never an attached picture.
    video_codecs: tuple[str, ...]
    cover_bytes: int
    #: First audio stream's codec, empty when there is none.
    audio_codec: str = ""
    duration_sec: float = 0.0
    audio_kbps: int = 0

    @property
    def has_video(self) -> bool:
        return bool(self.video_codecs)

    @property
    def needs_repair(self) -> bool:
        return self.has_video or self.cover_bytes > DEFAULT_COVER_MAX_BYTES

    @property
    def lossless(self) -> bool:
        return self.audio_codec in LOSSLESS_CODECS

    @property
    def low_bitrate(self) -> bool:
        return not self.lossless and 0 < self.audio_kbps < LOW_BITRATE_KBPS


@dataclass(frozen=True)
class RepairResult:
    """One repaired file: where it went, and what it stopped costing."""

    path: str
    size_before: int
    size_after: int
    dropped_video: bool
    cover_before: int
    cover_after: int

    @property
    def saved_bytes(self) -> int:
        return max(0, self.size_before - self.size_after)


class RepairUnavailable(RuntimeError):
    """ffmpeg is missing, so nothing here can run. Never a reason to lose a file."""


def _ffmpeg() -> str:
    from shared.media.ffmpeg_runtime import ffmpeg_executable, resolve_ffmpeg

    if resolve_ffmpeg() is None:
        raise RepairUnavailable("ffmpeg is not available")
    return ffmpeg_executable()


def _ffprobe() -> str:
    binary = _ffmpeg()
    probe = Path(binary).with_name("ffprobe" + Path(binary).suffix)
    return str(probe) if probe.exists() else "ffprobe"


def _run(args: list[str], **kwargs: Any) -> subprocess.CompletedProcess:
    from shared.process_runner import run, process_deadline
    code, output = run(args, deadline=process_deadline() or time.monotonic() + 600,
                       diagnostics=False, **kwargs)
    return subprocess.CompletedProcess(args, code, output, output)


def extract_cover(path: str | Path) -> Optional[bytes]:
    """The artwork inside a file, or None. Delegates to the one extractor."""
    from shared.media.audio_files import AudioProcessor

    try:
        return AudioProcessor.extract_cover_art(str(path))
    except Exception as exc:  # pragma: no cover — artwork is never load-bearing
        logger.debug("library_repair: could not read artwork from %s: %s", path, exc)
        return None


def inspect_file(path: str | Path) -> Optional[FileShape]:
    """What this file carries, or None when ffprobe cannot read it."""
    target = Path(path)
    if not target.is_file():
        return None
    try:
        probe = _run([
            _ffprobe(), "-v", "error", "-show_entries",
            "stream=codec_type,codec_name,bit_rate:format=duration,bit_rate", "-of", "json", str(target),
        ])
    except (OSError, RepairUnavailable):
        return None
    if probe.returncode != 0:
        return None
    try:
        report = json.loads(probe.stdout or "{}")
    except json.JSONDecodeError:
        return None
    streams = report.get("streams") or []
    try:
        duration = float((report.get("format") or {}).get("duration") or 0)
    except (TypeError, ValueError):
        duration = 0.0
    video = tuple(
        str(stream.get("codec_name"))
        for stream in streams
        if stream.get("codec_type") == "video" and stream.get("codec_name") not in STILL_IMAGE_CODECS
    )
    audio_stream = next((stream for stream in streams if stream.get("codec_type") == "audio"), {})
    audio = str(audio_stream.get("codec_name") or "")
    try:
        # A container without per-stream figures (Opus in WebM) only reports
        # the whole file's rate, which is still close enough for a threshold.
        kbps = int(audio_stream.get("bit_rate") or (report.get("format") or {}).get("bit_rate") or 0) // 1000
    except (TypeError, ValueError):
        kbps = 0
    cover = extract_cover(target)
    return FileShape(
        path=str(target),
        size_bytes=target.stat().st_size,
        video_codecs=video,
        cover_bytes=len(cover or b""),
        audio_codec=audio,
        duration_sec=duration,
        audio_kbps=kbps,
    )


def _audio_fingerprint(path: str | Path) -> Optional[str]:
    """MD5 of the *decoded* audio — the thing a remux must not change."""
    try:
        result = _run([_ffmpeg(), "-v", "error", "-i", str(path), "-map", "0:a:0", "-f", "md5", "-"])
    except (OSError, RepairUnavailable):
        return None
    if result.returncode != 0:
        return None
    line = (result.stdout or "").strip()
    return line.split("=", 1)[1] if "=" in line else None


def shrink_cover(
    data: bytes,
    *,
    max_edge: int = DEFAULT_COVER_MAX_EDGE,
    max_bytes: int = DEFAULT_COVER_MAX_BYTES,
) -> Optional[bytes]:
    """The same artwork, small enough to stop blocking the first note.

    Returns None when the image cannot be read, which leaves the caller free to
    keep whatever it already had rather than lose the cover to a repair.
    """
    if not data:
        return None
    try:
        from PIL import Image

        image = Image.open(io.BytesIO(data))
        if image.mode not in ("RGB", "L"):
            image = image.convert("RGB")
        image.thumbnail((max_edge, max_edge), Image.LANCZOS)
        for quality in (85, 75, 65):
            buffer = io.BytesIO()
            image.save(buffer, "JPEG", quality=quality, optimize=True)
            if buffer.tell() <= max_bytes:
                return buffer.getvalue()
        return buffer.getvalue()
    except Exception as exc:  # pragma: no cover — artwork is never load-bearing
        logger.debug("library_repair: could not shrink artwork: %s", exc)
        return None


def embed_cover(path: str | Path, data: bytes) -> bool:
    """Put artwork back into a repaired file. JPEG bytes, every container."""
    target = Path(path)
    suffix = target.suffix.lower()
    try:
        if suffix in (".m4a", ".mp4"):
            from mutagen.mp4 import MP4, MP4Cover

            audio = MP4(str(target))
            audio["covr"] = [MP4Cover(data, imageformat=MP4Cover.FORMAT_JPEG)]
            audio.save()
            return True
        if suffix == ".flac":
            from mutagen.flac import FLAC, Picture

            audio = FLAC(str(target))
            audio.clear_pictures()
            picture = Picture()
            picture.type = 3
            picture.mime = "image/jpeg"
            picture.data = data
            audio.add_picture(picture)
            audio.save()
            return True
        if suffix == ".mp3":
            from mutagen.id3 import APIC, ID3, ID3NoHeaderError

            try:
                audio = ID3(str(target))
            except ID3NoHeaderError:
                audio = ID3()
            audio.delall("APIC")
            audio.add(APIC(encoding=3, mime="image/jpeg", type=3, desc="Cover", data=data))
            audio.save(str(target), v2_version=3)
            return True
    except Exception as exc:  # pragma: no cover — artwork is never load-bearing
        logger.debug("library_repair: could not embed artwork into %s: %s", target, exc)
    return False


def repair_file(
    path: str | Path,
    *,
    destination: Optional[str | Path] = None,
    cover_max_edge: int = DEFAULT_COVER_MAX_EDGE,
    cover_max_bytes: int = DEFAULT_COVER_MAX_BYTES,
    verify: bool = True,
) -> Optional[RepairResult]:
    """Drop video streams and cap the artwork, leaving the audio untouched.

    Returns None when there was nothing to do. Raises nothing on a bad remux:
    the original file is left exactly as it was and the failure is logged, so a
    repair pass can never be the reason a library loses a song.
    """
    shape = inspect_file(path)
    if shape is None or not shape.needs_repair:
        return None

    source = Path(shape.path)
    suffix = REMUXABLE.get(source.suffix.lower())
    if suffix is None:
        return None

    cover = extract_cover(source)
    # Preserve before any destructive reduction, even for pre-registration downloads.
    from shared.media.artwork import artwork_store
    original_art = None
    if cover:
        try:
            from shared.media.audio_files import AudioProcessor
            original_ref = artwork_store().ref(AudioProcessor.calculate_hash(str(source)))
            original_art = (original_ref['hash'] if original_ref else None) or artwork_store().put(cover)
        except Exception as exc:
            logger.warning("Cannot preserve artwork; leaving audio untouched: %s", exc)
            return None
    smaller = shrink_cover(cover, max_edge=cover_max_edge, max_bytes=cover_max_bytes) if cover else None
    before = _audio_fingerprint(source) if verify else None

    handle, temporary = tempfile.mkstemp(prefix=".repair-", suffix=suffix, dir=str(source.parent))
    os.close(handle)
    temp_path = Path(temporary)
    try:
        remux = _run([
            _ffmpeg(), "-y", "-i", str(source),
            # Audio only: this is what drops both the video track and the
            # attached picture. The artwork comes back below, sized.
            "-map", "0:a", "-c", "copy", "-map_metadata", "0",
            "-movflags", "+faststart", str(temp_path),
        ])
        if remux.returncode != 0 or not temp_path.exists() or temp_path.stat().st_size == 0:
            logger.warning("library_repair: remux failed for %s: %s", source, (remux.stderr or "").strip()[:200])
            return None

        if verify:
            after = _audio_fingerprint(temp_path)
            if not before or not after or before != after:
                logger.warning("library_repair: audio changed while repairing %s — leaving it alone", source)
                return None

        if smaller:
            embed_cover(temp_path, smaller)
        elif cover:
            # The image could not be re-encoded; keeping the original artwork
            # beats losing it, even at its original size.
            embed_cover(temp_path, cover)

        repaired_size = temp_path.stat().st_size
        copying = destination is not None
        target = Path(destination) if copying else source.with_suffix(suffix)
        target.parent.mkdir(parents=True, exist_ok=True)
        if repaired_size >= shape.size_bytes:
            # Nothing gained. Not an error, just not worth rewriting a file, or
            # publishing a copy under a new identity, for.
            return None
        if original_art:
            try:
                artwork_store().bind(AudioProcessor.calculate_hash(str(temp_path)), original_art,
                                     original_ref["source"] if original_ref else "embedded", only_missing=True)
            except Exception as exc:
                logger.warning("Cannot publish preserved artwork; leaving audio untouched: %s", exc)
                return None
        # A scanned external library is borrowed, never owned. Its repaired copy
        # may cross filesystems into Soundsible's pool, so use shutil there and
        # deliberately preserve the source. Managed files remain an atomic local
        # replace and discard only their obsolete container sibling.
        if copying:
            shutil.move(str(temp_path), str(target))
        else:
            os.replace(temp_path, target)
        if not copying and target != source and source.exists():
            source.unlink()
        return RepairResult(
            path=str(target),
            size_before=shape.size_bytes,
            size_after=repaired_size,
            dropped_video=shape.has_video,
            cover_before=shape.cover_bytes,
            cover_after=len(smaller or cover or b""),
        )
    finally:
        if temp_path.exists():
            try:
                temp_path.unlink()
            except OSError:
                pass


def restore_original(
    track: Any,
    shape: FileShape,
    pool: Path,
    fetch_original: Callable[[str], Optional[Path]],
    log: Callable[[str], None],
) -> Optional[Any]:
    """Replace a badly acquired YouTube file with the stream YouTube serves.

    Two acquisitions went wrong. The old `ultra` profile converted YouTube's
    Opus or AAC to FLAC: the same sound at up to twelve times the size. And
    asking only the android, ios and web clients left some downloads with the
    49k AAC tier, because those clients no longer see the 130k stream. Both
    are fixed by downloading the same video id again, without converting.

    Returns the track pointing at the new file, or None with the stored file
    left exactly as it was: when the download fails, when it is not a lossy
    stream, when it is not clearly better than a lossy file already stored, or
    when its length says it is not the same recording.
    """
    from shared.media.audio_files import AudioProcessor
    from shared.media.artwork import artwork_store

    try:
        fetched = fetch_original(track.youtube_id)
    except Exception as exc:
        log(f"   could not download the original: {str(exc).strip()[:200]}")
        return None
    if not fetched or not Path(fetched).is_file():
        log("   could not download the original")
        return None
    fetched = Path(fetched)
    try:
        fresh = inspect_file(fetched)
        if fresh is None or not fresh.audio_codec or fresh.lossless:
            log("   the download is not a lossy stream; keeping the stored file")
            return None
        if not shape.lossless and fresh.audio_kbps < shape.audio_kbps * MIN_BITRATE_GAIN:
            log(
                f"   YouTube still serves {fresh.audio_kbps} kbps against {shape.audio_kbps} "
                "stored; keeping the stored file"
            )
            return None
        if (
            shape.duration_sec
            and fresh.duration_sec
            and abs(shape.duration_sec - fresh.duration_sec) > RESTORE_DURATION_TOLERANCE_SEC
        ):
            log(
                f"   the download lasts {fresh.duration_sec:.0f}s, the stored file "
                f"{shape.duration_sec:.0f}s; keeping the stored file"
            )
            return None

        store = artwork_store()
        current = store.ref(track.id)
        art = current["hash"] if current else None
        if not art:
            cover = extract_cover(shape.path)
            art = store.put(cover) if cover else None

        new_hash = AudioProcessor.calculate_hash(str(fetched))
        extension = fetched.suffix.lstrip(".").lower()
        size = fetched.stat().st_size
        if art:
            store.bind(new_hash, art, current["source"] if current else "embedded", only_missing=True)
        pool.mkdir(parents=True, exist_ok=True)
        shutil.move(str(fetched), str(pool / f"{new_hash}.{extension}"))
    except Exception as exc:
        log(f"   could not store the original: {exc}")
        return None
    finally:
        if fetched.exists():
            fetched.unlink(missing_ok=True)

    duration = fresh.duration_sec or getattr(track, "duration", 0) or 0
    original_name = getattr(track, "original_filename", None)
    return replace(
        track,
        id=new_hash,
        file_hash=new_hash,
        file_size=size,
        format=extension,
        bitrate=int(size * 8 / duration / 1000) if duration else getattr(track, "bitrate", 0),
        original_filename=str(Path(original_name).with_suffix(f".{extension}")) if original_name else original_name,
        audio_quality="lossy",
        local_path=None,
    )


def repair_library(
    tracks: Iterable[Any],
    tracks_dir: str | Path,
    *,
    dry_run: bool = True,
    limit: int = 0,
    progress: Optional[Callable[[str], None]] = None,
    cover_max_edge: int = DEFAULT_COVER_MAX_EDGE,
    cover_max_bytes: int = DEFAULT_COVER_MAX_BYTES,
    fetch_original: Optional[Callable[[str], Optional[Path]]] = None,
) -> dict[str, Any]:
    """Repair every stored file that carries video or oversized artwork.

    With `fetch_original`, a song from YouTube stored in a lossless codec or at
    a low bitrate is also downloaded again (see `restore_original`).

    Returns ``{"repaired", "saved_bytes", "id_map", "tracks", "dry_run"}``.
    Repairing changes a file's bytes, and the hash of those bytes *is* the track
    id, so `id_map` is what the caller must hand to `remap_track_ids_for_all_users`
    and to the favourites manager.

    Every track comes back in `tracks`, repaired or not, built with
    `dataclasses.replace` — never rebuilt field by field, which would drop
    `youtube_id`, `musicbrainz_id` and `added_at` from everything it touches.
    """
    from shared.path_resolver import resolve_local_track_path
    from shared.media.audio_files import AudioProcessor

    def log(message: str) -> None:
        if progress:
            progress(message)
        else:
            logger.info("library_repair: %s", message)

    pool = Path(tracks_dir)
    id_map: dict[str, str] = {}
    updated: list[Any] = []
    repaired = saved = 0

    for track in tracks:
        if limit and repaired >= limit:
            updated.append(track)
            continue
        path = resolve_local_track_path(track)
        shape = inspect_file(path) if path else None
        if (
            fetch_original is not None
            and shape is not None
            and (shape.lossless or shape.low_bitrate)
            and getattr(track, "youtube_id", None)
            # A scanned folder is borrowed, never owned: its files stay as they are.
            and Path(path).resolve().is_relative_to(pool.resolve())
        ):
            reason = (
                f"{shape.audio_codec} decoded from YouTube" if shape.lossless
                else f"{shape.audio_kbps} kbps {shape.audio_codec}"
            )
            log(f"{track.artist} — {track.title}: {reason}, {shape.size_bytes // 1024 // 1024} MB")
            if dry_run:
                repaired += 1
                # The ceiling, as below. A low-bitrate file grows when restored.
                saved += shape.size_bytes if shape.lossless else 0
                updated.append(track)
                continue
            refreshed = restore_original(track, shape, pool, fetch_original, log)
            if refreshed is None:
                updated.append(track)
                continue
            if refreshed.id != track.id:
                from shared.collection.library_lifecycle import retire
                retire(track)
                id_map[track.id] = refreshed.id
            updated.append(refreshed)
            repaired += 1
            saved += max(0, shape.size_bytes - refreshed.file_size)
            log(f"   -> {shape.size_bytes // 1024 // 1024} MB to {refreshed.file_size // 1024 // 1024} MB")
            continue
        if shape is None or not shape.needs_repair:
            updated.append(track)
            continue

        detail = []
        if shape.has_video:
            detail.append(f"video {'+'.join(shape.video_codecs)}")
        if shape.cover_bytes > cover_max_bytes:
            detail.append(f"cover {shape.cover_bytes // 1024} KB")
        log(f"{track.artist} — {track.title}: {', '.join(detail)}")
        if dry_run:
            repaired += 1
            saved += shape.size_bytes  # unknowable without doing it; report the ceiling
            updated.append(track)
            continue

        source = Path(path).resolve()
        # Always publish a new object. All accounts must commit their new
        # references before the old bytes can be retired.
        suffix = REMUXABLE.get(source.suffix.lower())
        if suffix is None:
            updated.append(track)
            continue
        external_destination = pool / f".repair-{track.id}{suffix}"

        result = repair_file(
            source,
            destination=external_destination,
            cover_max_edge=cover_max_edge,
            cover_max_bytes=cover_max_bytes,
        )
        if result is None:
            updated.append(track)
            continue

        new_hash = AudioProcessor.calculate_hash(result.path)
        extension = Path(result.path).suffix.lstrip(".")
        final_path = pool / f"{new_hash}.{extension}"
        if str(final_path) != result.path:
            shutil.move(result.path, str(final_path))
        duration = getattr(track, "duration", 0) or 0
        bitrate = int(result.size_after * 8 / duration / 1000) if duration else getattr(track, "bitrate", 0)
        refreshed = replace(
            track,
            id=new_hash,
            file_hash=new_hash,
            file_size=result.size_after,
            format=extension,
            bitrate=bitrate,
            local_path=None,
        )
        if refreshed.id != track.id:
            if source.is_relative_to(pool.resolve()):
                from shared.collection.library_lifecycle import retire
                retire(track)
            id_map[track.id] = refreshed.id
        updated.append(refreshed)
        repaired += 1
        saved += result.saved_bytes
        log(f"   -> {result.size_before // 1024 // 1024} MB to {result.size_after // 1024 // 1024} MB")

    return {
        "repaired": repaired,
        "saved_bytes": saved,
        "id_map": id_map,
        "tracks": updated,
        "dry_run": dry_run,
    }
