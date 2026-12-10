"""The YouTube discover graph: expand a seed into related videos, in the background.

The Discover feed (`discovery_feed.py`) schedules an expansion for every seed
whose related mix is not cached yet. The mix is persisted, and every account
that asked for it has its personalised feed rebuilt when it lands. Nothing here
ever blocks a request on yt-dlp.
"""

from __future__ import annotations

import logging
import threading
from concurrent.futures import Future, ThreadPoolExecutor

from shared import related_work
from shared.music_identity import adapt_youtube_rows

from .discovery_common import _get_api

logger = logging.getLogger(__name__)

_DISCOVER_MAX_WORKERS = 2

_discover_executor: ThreadPoolExecutor | None = None
#: video_id → its expansion, so one seed is never extracted twice at once.
_discover_inflight: dict[str, "Future[None]"] = {}
# Reentrant: an executor that runs the expansion inline (tests) re-enters it.
_discover_inflight_lock = threading.RLock()
#: video_id → the accounts whose Discover feed waits on its expansion.
_discover_refresh_users: dict[str, set[str | None]] = {}


def _get_discover_executor() -> ThreadPoolExecutor:
    global _discover_executor
    if _discover_executor is None:
        _discover_executor = ThreadPoolExecutor(
            max_workers=_DISCOVER_MAX_WORKERS, thread_name_prefix="discover-expand"
        )
    return _discover_executor


def _resolve_seed_yt_id(track) -> str:
    """Resolve a library Track to a YouTube video id, using the persistent
    resolution cache. Returns '' if unresolvable."""
    yt = getattr(track, "youtube_id", None)
    if yt and len(str(yt)) == 11:
        return str(yt)
    artist = (getattr(track, "artist", "") or "").strip()
    title = (getattr(track, "title", "") or "").strip()
    if not artist or not title:
        return ""
    from shared.catalog_resolution import resolve_candidates

    try:
        best, _ = resolve_candidates(
            _get_api()["get_downloader"], artist, title,
            getattr(track, "duration", None) or None, warm_preview=False,
        )
        return str(best.get("id") or "")
    except Exception as exc:
        logger.debug("discover: seed resolve failed for %s/%s: %s", artist, title, exc)
        return ""


def _expand_seed(video_id: str, user_id: str | None) -> None:
    """Extract one seed's related mix, persist it, and rebuild the Discover feed
    of every account that waits on it. Errors are logged and swallowed — a
    failed seed just contributes no recommendations."""
    from shared import request_scope
    from shared.identity.user_context import user_context

    results = None
    try:
        with request_scope.request_scope(), user_context(user_id):
            rows = related_work.submit(video_id, _get_api()["get_downloader"]).result()
            results = adapt_youtube_rows(rows)
    except Exception as exc:
        logger.debug("discover: expand failed for %s: %s", video_id, exc)
    with _discover_inflight_lock:
        # Under the same lock `_schedule_expand` registers in: a request
        # arriving after this sees no expansion in flight and starts its own.
        _discover_inflight.pop(video_id, None)
        refresh_users = _discover_refresh_users.pop(video_id, set())
    if not results:
        return
    users = list(dict.fromkeys([*refresh_users, user_id]))
    try:
        from shared.main.listening.discovery_common import _invalidate_personalized_cache_for_user
        from shared.main.listening.discovery_feed import _schedule_discovery_feed_refresh

        for uid in users:
            for cache_key, feed_limit in _invalidate_personalized_cache_for_user(uid):
                _schedule_discovery_feed_refresh(cache_key, uid, feed_limit, rotate=False)
    except Exception as exc:
        logger.debug("discover: feed refresh after %s failed: %s", video_id, exc)


def _schedule_expand(video_id: str) -> None:
    """Expand a seed unless it is already being expanded, and remember that the
    calling account's feed waits on it."""
    from shared.identity.user_context import current_user_id

    user_id = current_user_id()
    with _discover_inflight_lock:
        _discover_refresh_users.setdefault(video_id, set()).add(user_id)
        existing = _discover_inflight.get(video_id)
        if existing is not None and not existing.done():
            return
        _discover_inflight[video_id] = _get_discover_executor().submit(_expand_seed, video_id, user_id)
