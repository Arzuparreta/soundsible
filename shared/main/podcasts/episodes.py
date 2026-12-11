"""Followed and directory episode reads, shared by Pages and the v0 routes."""

from __future__ import annotations

import logging
import threading
import time
from contextlib import nullcontext
from dataclasses import replace
from typing import Any, Dict, List, Optional

from shared.collection.library_lifecycle import coordinated
from shared.main.podcasts import subscriptions as subscriptions_service
from shared.main.podcasts.rss import assert_safe_http_url, check_feed, fetch_feed_body, parse_feed
from shared.collection.models import LibraryMetadata

logger = logging.getLogger(__name__)

# How long a followed show's feed is taken as read. Opening a show looks at its
# feed again past this, so a new episode is there the next time it is opened;
# within it, going back and forth between a show and its episodes costs nothing.
_RECHECK_SEC = 60
_fetch_lock = threading.Lock()


def _get_api():
    from shared.collection.user_cores import ensure_library_metadata
    from shared.presence.realtime import emit_to_user

    return {
        "ensure_library_metadata": ensure_library_metadata,
        "emit_to_user": emit_to_user,
    }


def _adopt_show_image(sub: Dict[str, Any], show: Dict[str, str]) -> bool:
    """Gives a followed show the artwork its feed carries. That is the image
    its episodes inherit, and usually the largest there is: a directory row
    may only offer Apple's 100x100 thumbnail. True when it changed."""
    image = show.get("image_url") or ""
    if not image or sub.get("image_url") == image:
        return False
    sub["image_url"] = image
    return True


def subscription_episodes(feed_id: str, *, cached: bool = False, refresh: bool = False):
    api = _get_api()
    _, metadata = api["ensure_library_metadata"]()
    if not metadata:
        return {"error": "Library not loaded"}, 404
    sub = subscriptions_service.subscription_by_id(metadata, feed_id)
    if not sub:
        return {"error": "Unknown feed"}, 404
    rss_url = (sub.get("rss_url") or "").strip()
    if not rss_url:
        return {"error": "Invalid subscription"}, 400

    # `cached` answers from what was kept without going to the feed, for the
    # page to show at once; the read that follows it looks at the feed for
    # anything new. `refresh` reads the feed whole, whenever it was last read.
    cache = _kept(metadata, feed_id)
    if cache is not None and not refresh and (cached or not _due(feed_id)):
        return _episodes_answer(feed_id, sub, cache["episodes"], cache.get("next"), changed=False)

    with _fetch_lock:
        # Another request for the same show may have looked while this one
        # waited; what it found is in the cache now.
        _, metadata = api["ensure_library_metadata"]()
        sub = subscriptions_service.subscription_by_id(metadata, feed_id) if metadata else None
        if not sub or (sub.get("rss_url") or "").strip() != rss_url:
            return {"error": "Unknown feed"}, 404
        cache = _kept(metadata, feed_id)
        if cache is not None and not refresh and not _due(feed_id):
            return _episodes_answer(feed_id, sub, cache["episodes"], cache.get("next"), changed=False)
        # Kept before the cache held the show's artwork: read in full once, so
        # the subscription takes the feed's artwork even if nothing changed.
        stale = cache is not None and "show_image" not in cache
        try:
            looked = check_feed(rss_url, None if refresh or stale or cache is None else cache.get("validators"))
        except Exception as e:
            # What was kept stands untouched: a failed read used to be saved
            # as a fresh one, which hid new episodes for another half hour.
            logger.warning("RSS refresh failed for %s: %s", feed_id, e)
            if cache is None or refresh:
                return {"error": str(e)}, 502
            subscriptions_service.checked[feed_id] = time.monotonic()
            return _episodes_answer(feed_id, sub, cache["episodes"], cache.get("next"), changed=False)
        unchanged = looked.page is None or (cache is not None and not stale and subscriptions_service.digest(looked.page.xml) == cache.get("digest"))
        if unchanged:
            if cache is None:
                return {"error": "Feed has no cached episodes"}, 502
            episodes, next_after = cache["episodes"], cache.get("next")
            updated_cache = {**cache, "validators": looked.validators}
        else:
            show, episodes = parse_feed(looked.page.xml, rss_url)
            next_after = looked.page.next
            updated_cache = subscriptions_service.cached_episodes(episodes, next_after, looked, show["image_url"])

        artwork_changed = False
        needs_save = updated_cache != cache
        with coordinated() if needs_save else nullcontext():
            lib, metadata = api["ensure_library_metadata"]()
            sub = subscriptions_service.subscription_by_id(metadata, feed_id) if metadata else None
            if not sub or (sub.get("rss_url") or "").strip() != rss_url:
                return {"error": "Unknown feed"}, 404
            current = _kept(metadata, feed_id)
            if current is not None and current != cache:
                return _episodes_answer(feed_id, sub, current["episodes"], current.get("next"), changed=True)
            if needs_save:
                subscriptions = metadata.podcast_subscriptions
                if not unchanged:
                    old_sub, sub = sub, sub.copy()
                    artwork_changed = _adopt_show_image(sub, show)
                    if artwork_changed:
                        subscriptions = [sub if value is old_sub else value for value in subscriptions]
                lib.require_saved(metadata=replace(metadata, podcast_subscriptions=subscriptions,
                                                   podcast_episode_cache={**metadata.podcast_episode_cache, feed_id: updated_cache}))
        subscriptions_service.checked[feed_id] = time.monotonic()
    if artwork_changed:
        api["emit_to_user"]("library_updated")
    return _episodes_answer(feed_id, sub, episodes, next_after, changed=not unchanged)


def _kept(metadata: LibraryMetadata, feed_id: str) -> Optional[Dict[str, Any]]:
    cache = metadata.podcast_episode_cache.get(feed_id) if isinstance(metadata.podcast_episode_cache, dict) else None
    return cache if isinstance(cache, dict) and isinstance(cache.get("episodes"), list) else None


def _due(feed_id: str) -> bool:
    last = subscriptions_service.checked.get(feed_id)
    return last is None or time.monotonic() - last >= _RECHECK_SEC


def _episodes_answer(feed_id: str, sub: Dict[str, Any], episodes: List[Dict[str, Any]], next_after: Any, changed: bool):
    """`changed` says the list is not the one the page was last given, so a
    page already showing the show has something to replace."""
    return {
        "feed_id": feed_id,
        "subscription": sub,
        "episodes": episodes,
        "next": next_after if isinstance(next_after, int) else None,
        "changed": changed,
    }, 200

def feed_by_url(rss_url: str, after: int = 0):
    if not rss_url:
        return {"error": "rss_url required"}, 400
    try:
        assert_safe_http_url(rss_url)
    except ValueError as exc:
        return {"error": str(exc)}, 400
    try:
        result = fetch_feed_body(rss_url, after)
        show, episodes = parse_feed(result.xml, rss_url)
    except Exception as exc:
        logger.warning("RSS browse fetch failed: %s", exc)
        return {"error": str(exc)}, 502
    return {"rss_url": rss_url, "show": show, "episodes": episodes, "next": result.next}, 200
