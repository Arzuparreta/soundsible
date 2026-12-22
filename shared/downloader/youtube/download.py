"""Fetching a video's audio to a file with the yt-dlp CLI."""

from __future__ import annotations

import logging
import os
import re
import subprocess
import time
import uuid
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional

from shared.venv_utils import get_subprocess_python
from shared.process_runner import media_budget, process_deadline

from ..config import DEFAULT_QUALITY, QUALITY_PROFILES
from . import visitors
from .ytdlp import (
    YDL_FORMAT_AUDIO,
    Cookies,
    add_cli_network_args,
    download_resilience_args,
    should_retry_with_cookies,
)

logger = logging.getLogger(__name__)

_PROGRESS_LINE = re.compile(
    r"\[download\]\s+(?P<pct>\d+\.?\d*)%\s+of\s+(?:~\s*)?(?P<total>[\d.]+)(?P<tunit>[KMGT]?i?B)"
    r"(?:\s+at\s+(?P<speed>\S+))?(?:\s+ETA\s+(?P<eta>\S+))?",
    re.IGNORECASE,
)
# Some yt-dlp builds print "100% of 3.21MiB in 00:05", with no speed or ETA.
_PROGRESS_IN = re.compile(
    r"\[download\]\s+(?P<pct>\d+\.?\d*)%\s+of\s+(?:~\s*)?(?P<total>[\d.]+)(?P<tunit>[KMGT]?i?B)\s+in\s+",
    re.IGNORECASE,
)
# What a limited visitor's download ends in: the CDN stops after the first MiB.
_FORBIDDEN = re.compile(r"HTTP Error 403|403: Forbidden", re.IGNORECASE)
_UNIT_BYTES = {
    "B": 1,
    "KIB": 1024, "KB": 1024,
    "MIB": 1024**2, "MB": 1024**2,
    "GIB": 1024**3, "GB": 1024**3,
    "TIB": 1024**4, "TB": 1024**4,
}


def _size_str_to_bytes(amount: str, unit: str) -> Optional[int]:
    try:
        value = float(amount)
    except (TypeError, ValueError):
        return None
    factor = _UNIT_BYTES.get((unit or "").strip().upper().replace("İ", "I"))
    return int(value * factor) if factor else None


def parse_progress(line: str) -> Optional[Dict[str, Any]]:
    """A progress update from one line of yt-dlp output, or None."""
    if "[ExtractAudio]" in line or "[Metadata]" in line or "[Merger]" in line:
        return {"phase": "processing"}
    if "Post-processing" in line:
        return {"phase": "processing"}
    m = _PROGRESS_LINE.search(line)
    speed = eta = None
    if m:
        speed = m.group("speed")
        eta = m.group("eta")
    else:
        m = _PROGRESS_IN.search(line)
    if not m:
        return None
    out: Dict[str, Any] = {
        "phase": "downloading",
        "percent": min(100.0, max(0.0, float(m.group("pct")))),
        "speed": speed.strip() if speed else None,
        "eta": eta.strip() if eta else None,
    }
    total_b = _size_str_to_bytes(m.group("total"), m.group("tunit"))
    if total_b is not None:
        out["total_bytes"] = total_b
    return out


def audio_only(path: Path) -> Path:
    """Strip anything that is not the music before this file becomes a track.

    `YDL_FORMAT_AUDIO` ends in `worst[acodec!=none]`, which is the right last
    resort for availability — a song that only exists inside a progressive
    upload is still a song — but what it hands back is a 360p video with the
    audio muxed in. Stored as-is it costs the listener four times the bytes of
    the music, and `--embed-thumbnail`'s 1280x720 PNG then sits in the header,
    where a decoder must read all of it before the first sample. One library
    reached 95 of 95 MP4s like that.

    The clean-up is a remux, so the audio is untouched, and it runs before the
    hash is taken: the file that enters the library is the file it is named
    after, and no track id has to be remapped.
    """
    try:
        from shared.collection.library_repair import repair_file

        result = repair_file(path)
        return Path(result.path) if result else path
    except subprocess.TimeoutExpired:
        raise
    except Exception as exc:  # never let tidying cost a completed download
        logger.debug("Could not strip non-audio streams from %s: %s", path, exc)
        return path


def _yt_dlp_args(
    output_template: str, *, convert_to: Optional[Dict[str, Any]], visitor: Optional[str] = None,
) -> List[str]:
    args = [get_subprocess_python(), "-u", "-m", "yt_dlp", "-f", YDL_FORMAT_AUDIO]
    if convert_to:
        # `best` keeps the stream's own codec. Converting YouTube's Opus or AAC
        # to FLAC stores the same sound at up to twelve times the size.
        codec = convert_to["format"]
        args.extend(["-x", "--audio-format", codec])
        if convert_to.get("bitrate", 0) > 0 and codec == "mp3":
            args.extend(["--audio-quality", str(convert_to["bitrate"])])
    add_cli_network_args(args)
    args.extend(download_resilience_args())
    # yt-dlp's own default first, as the stream resolver does. The android and
    # ios responses now arrive without their audio URLs (no PO token), and web
    # alone may offer only the 49k AAC (itag 139), which `bestaudio[ext=m4a]`
    # then happily picks.
    youtube = "youtube:player_client=default,android,ios"
    if visitor:
        youtube += f";visitor_data={visitor}"
    args.extend([
        "--extractor-args", youtube,
        "--add-metadata",
        "--embed-thumbnail",
        "--parse-metadata", "playlist_index:%(track_number)s",
        "-o", output_template,
        "--retries", "10",
        "--no-warnings",
        "--newline",
        "--progress",
    ])
    return args


@media_budget(600)
def download_audio(
    url: str,
    temp_dir: Path,
    cookies: Cookies,
    quality: str,
    progress_callback: Optional[Callable[..., None]] = None,
) -> Path:
    """Download a video's audio into `temp_dir` and return the file.

    Native audio first: no re-encode is faster and fails less with unusual
    uploads. It asks as one of the visitors the station has verified, because
    left to itself yt-dlp draws one at random and about one in four cannot
    download anything longer than a MiB (see `visitors`); a refusal is retried
    once as another. Then the same with cookies, when the failure is one signing
    in can fix. Converting to the quality profile's codec is the last resort.
    Raises with yt-dlp's output when every attempt fails.
    """
    temp_filename = f"temp_{os.getpid()}_{time.time_ns()}_{uuid.uuid4().hex[:6]}"
    output_template = str(temp_dir / f"{temp_filename}.%(ext)s")
    profile = QUALITY_PROFILES.get(quality) or QUALITY_PROFILES.get(DEFAULT_QUALITY) or QUALITY_PROFILES["high"]
    cookie_args = cookies.cli_args()

    deadline = process_deadline()

    def run(args: List[str]) -> tuple[int, str]:
        from shared.process_runner import run as run_child

        def progress(line):
            if progress_callback:
                try:
                    parsed = parse_progress(line)
                    if parsed:
                        progress_callback(parsed)
                except Exception as exc:
                    logger.debug("progress_callback error: %s", exc)
        return run_child(args, cwd=str(temp_dir), deadline=deadline, on_line=progress)

    def downloaded() -> Optional[Path]:
        for path in sorted(temp_dir.glob(f"{temp_filename}.*")):
            if path.suffix.lower() in {'.m4a', '.mp4', '.webm', '.mp3', '.ogg', '.opus', '.flac', '.wav'}:
                return audio_only(path)
        return None

    try:
        for _ in range(2):
            visitor = visitors.pool.take()
            returncode, output = run([*_yt_dlp_args(output_template, convert_to=None, visitor=visitor), url])
            if returncode == 0 and (path := downloaded()):
                if path.stat().st_size > visitors.PROBE_OFFSET:
                    visitors.pool.confirm(visitor)
                return path
            if not visitor or not _FORBIDDEN.search(output or ""):
                break
            visitors.pool.reject(visitor, limited=True)

        native = _yt_dlp_args(output_template, convert_to=None)
        if returncode != 0 and cookie_args and should_retry_with_cookies(output):
            returncode, output = run([*native, *cookie_args, url])
            if returncode == 0 and (path := downloaded()):
                return path

        # An account brings its own visitor: only an anonymous call needs one.
        visitor = None if cookie_args else visitors.pool.take()
        last_resort = _yt_dlp_args(output_template, convert_to=profile, visitor=visitor)
        returncode, output = run([*last_resort, *cookie_args, url])
        if returncode == 0 and (path := downloaded()):
            return path

        raise Exception(output or f"yt-dlp exited {returncode}")
    except BaseException:
        # Only this attempt's UUID prefix is removed; completed library audio
        # and other workers' files never participate in cancellation cleanup.
        for path in temp_dir.glob(f"{temp_filename}.*"):
            if path.is_file() or path.is_symlink():
                path.unlink(missing_ok=True)
        raise
