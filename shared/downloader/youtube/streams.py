"""Resolving a video to an audio URL that playback can fetch.

Two ways, cheapest first. The direct one asks YouTube's player endpoint once,
over a pooled connection and as a visitor known to receive whole songs. When it
has no answer — or the caller says its answers are being refused — yt-dlp
extracts the video as it always did: slower, but it knows more clients, reads
the operator's cookies and is updated when YouTube changes.
"""

from __future__ import annotations

import logging
import threading
import time
from collections import deque
from typing import Any, Dict, Optional

import yt_dlp

from shared.media.stream_resolution import ResolvedStream, resolved_stream

from . import innertube
from .ids import watch_url
from .visitors import pool
from .ytdlp import YDL_FORMAT_AUDIO_PREVIEW, Cookies, apply_network_options, force_ipv4, js_runtimes, yt_proxy

logger = logging.getLogger(__name__)

#: Visitors asked per song before leaving it to yt-dlp. A refused one says
#: nothing about the next, and asking costs a tenth of a second.
_DIRECT_ATTEMPTS = 3


class _Health:
    """How recent songs were resolved, so a change at YouTube is noticed here
    before a listener reports that music starts slowly."""

    WINDOW = 20
    WARN_EVERY_SEC = 3600

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self.reset()

    def reset(self) -> None:
        with self._lock:
            self._recent: deque[tuple[str, int]] = deque(maxlen=self.WINDOW)
            self._last_miss = ""
            self._warned_at: Optional[float] = None

    def record(self, path: str, milliseconds: int) -> None:
        """`path` is `direct`, `extracted` or `failed`."""
        with self._lock:
            self._recent.append((path, milliseconds))
            missed = sum(1 for used, _ in self._recent if used != "direct")
            now = time.monotonic()
            if (len(self._recent) < self.WINDOW or missed * 2 < self.WINDOW
                    or (self._warned_at is not None and now - self._warned_at < self.WARN_EVERY_SEC)):
                return
            self._warned_at = now
            reason = self._last_miss or "unknown"
        logger.warning(
            "[Resolver] %d of the last %d songs needed the slow path (last reason: %s). "
            "YouTube may have changed; check for a newer yt-dlp", missed, self.WINDOW, reason,
        )

    def missed(self, reason: str) -> None:
        with self._lock:
            self._last_miss = reason[:120]

    def stats(self) -> Dict[str, Any]:
        with self._lock:
            recent = list(self._recent)
            last_miss = self._last_miss
        result: Dict[str, Any] = {"recent": len(recent), "last_direct_miss": last_miss or None}
        for path in ("direct", "extracted", "failed"):
            times = sorted(taken for used, taken in recent if used == path)
            result[path] = {"count": len(times), "median_ms": times[len(times) // 2] if times else None}
        return result


health = _Health()


def stats() -> Dict[str, Any]:
    """What the diagnostics report says about stream resolution."""
    return {**health.stats(), "visitors": pool.stats()}


def _remember_artwork(video_id: str, info: Dict[str, Any]) -> None:
    """Keep the cover references this answer carried, without waiting for the disk.

    Their transaction used to run on the loop between the listener's click and
    the audio, and on a busy hard drive it was the longest step of the two.
    """
    try:
        from shared.media import artwork_sources

        from .artwork import candidates

        artwork_sources.observe(video_id, candidates(info))
    except Exception:
        logger.debug("Cannot retain optional artwork references", exc_info=True)


def _direct(video_id: str) -> Optional[ResolvedStream]:
    """One player request as a pooled visitor, or None when yt-dlp should try."""
    proxy = yt_proxy()
    started = time.monotonic()
    for _ in range(_DIRECT_ATTEMPTS):
        visitor = pool.take()
        if visitor is None:
            health.missed("no visitor available")
            return None
        try:
            answer = innertube.player(video_id, visitor)
            chosen = innertube.pick_audio(answer)
        except innertube.VisitorRejected as exc:
            health.missed(str(exc))
            pool.reject(visitor)
            continue
        except innertube.InnertubeError as exc:
            health.missed(str(exc))
            logger.info("[Preview] Direct resolution of %s: %s; asking yt-dlp", video_id, exc)
            return None
        details = answer.get("videoDetails") or {}
        _remember_artwork(video_id, details.get("thumbnail") or {})
        pool.refill(video_id)
        return resolved_stream(
            chosen["url"],
            egress="relay" if proxy else "direct",
            proxy_url=proxy or None,
            resolution_ms=round((time.monotonic() - started) * 1000),
            visitor=visitor,
        )
    return None


def _extract(
    video_id: str,
    opts: Dict[str, Any],
    *,
    egress: str,
    proxy_url: Optional[str] = None,
) -> tuple[Optional[ResolvedStream], bool]:
    """One yt-dlp extraction: `(stream, hard_error)`.

    A hard failure is one no other client or cookie can fix, so the caller
    stops instead of trying the next attempt.
    """
    started = time.monotonic()
    try:
        with yt_dlp.YoutubeDL(opts) as ydl:
            info = ydl.extract_info(watch_url(video_id), download=False)
    except Exception as exc:
        msg = str(exc) or exc.__class__.__name__
        if "Requested format is not available" in msg or "Sign in to confirm" in msg:
            return None, False
        logger.warning("[Preview] yt-dlp extract failed for %s: %s", video_id, msg[:300])
        return None, True
    if not isinstance(info, dict) or not info:
        return None, False
    # Optional references survive the signed URL's shorter cache lifetime.
    _remember_artwork(video_id, info)
    url = info.get("url")
    if not isinstance(url, str) or not url:
        for collection in (info.get("requested_formats") or [], info.get("formats") or []):
            for fmt in collection:
                candidate = fmt.get("url") if isinstance(fmt, dict) else None
                if isinstance(candidate, str) and candidate:
                    url = candidate
                    break
            if isinstance(url, str) and url:
                break
    if not isinstance(url, str) or not url:
        return None, False
    return (
        resolved_stream(
            url,
            egress="relay" if egress == "relay" else "direct",
            proxy_url=proxy_url,
            resolution_ms=round((time.monotonic() - started) * 1000),
        ),
        False,
    )


def get_resolved_stream(
    video_id: str, cookies: Cookies, *, skip_fast_path: bool = False
) -> Optional[ResolvedStream]:
    """Resolve audio together with the network path that owns the URL.

    `skip_fast_path` is for a caller whose directly resolved URLs keep being
    refused by the CDN: the refusal comes later, when the bytes are fetched, so
    only the caller knows that asking the same way again would fail the same way.
    """
    if not video_id or not str(video_id).strip():
        return None
    started = time.monotonic()
    path, stream = "direct", None if skip_fast_path else _direct(video_id)
    if stream is None:
        stream = _extracted(video_id, cookies)
        path = "extracted" if stream else "failed"
    health.record(path, round((time.monotonic() - started) * 1000))
    return stream


def _extracted(video_id: str, cookies: Cookies) -> Optional[ResolvedStream]:
    from shared.media.ffmpeg_runtime import apply_ytdlp_ffmpeg_options

    base_opts: Dict[str, Any] = {
        "quiet": True,
        "no_warnings": True,
        "noplaylist": True,
        "format": YDL_FORMAT_AUDIO_PREVIEW,
        "extractor_args": {"youtube": {"player_client": ["default", "android", "ios"]}},
    }
    runtimes = js_runtimes()
    if runtimes:
        base_opts["js_runtimes"] = runtimes
    proxy = yt_proxy()

    def direct(**extra: Any) -> Dict[str, Any]:
        # Not `apply_network_options`: that injects the configured relay and
        # would silently mislabel a direct result.
        opts = {**base_opts, **extra}
        apply_ytdlp_ffmpeg_options(opts)
        return opts

    cookie_file = cookies.usable_file()
    attempts: list[tuple[Dict[str, Any], str, Optional[str]]] = []
    # A relay is the primary path when configured. Its result retains the
    # proxy URL so every later byte follows the same egress.
    if proxy:
        attempts.append((apply_network_options({**base_opts, "proxy": proxy}), "relay", proxy))
    # The audio is fetched over the family this setting names, and a URL is only
    # good over the one that asked for it.
    only_ipv4 = force_ipv4()
    if cookie_file:
        source = "0.0.0.0" if only_ipv4 else "::"
        attempts.append((direct(cookiefile=cookie_file, source_address=source), "direct", None))
    attempts.append((direct(**({"source_address": "0.0.0.0"} if only_ipv4 else {})), "direct", None))
    if cookie_file and not only_ipv4:
        attempts.append((direct(cookiefile=cookie_file, source_address="0.0.0.0"), "direct", None))

    for opts, egress, proxy_url in attempts:
        result, hard_error = _extract(video_id, opts, egress=egress, proxy_url=proxy_url)
        if hard_error:
            return None
        if result:
            return result

    logger.warning("[Preview] All attempts failed for %s.", video_id)
    return None
