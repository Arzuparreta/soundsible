"""Following podcast shows: the account's subscriptions and what each keeps of its feed.

A subscription is a dict in `LibraryMetadata.podcast_subscriptions`
(`PodcastSubscription.to_dict`); what it keeps of its feed (the first
episodes, where the feed continues, the validators that tell whether it
changed) is `podcast_episode_cache[<subscription id>]`. Both are written
together, under the library lifecycle lock.

The podcast routes and the commands channel (`shared/main/commands.py`) follow
and unfollow shows through here.
"""

from __future__ import annotations

import hashlib
import logging
import time
import uuid
from dataclasses import replace
from typing import Any, Dict, List, Optional

from shared.collection.library_lifecycle import coordinated
from shared.collection.models import LibraryMetadata, PodcastSubscription
from shared.main.podcasts.rss import FeedCheck, assert_safe_http_url, check_feed, parse_feed

logger = logging.getLogger(__name__)

CACHED_EPISODES = 500
# When each followed show's feed was last looked at, on the monotonic clock.
# Kept in memory rather than with the cache, so that a look that finds nothing
# new writes nothing; after a restart a show is simply looked at once more.
checked: Dict[str, float] = {}


class SubscriptionError(Exception):
    def __init__(self, message: str, status: int = 400):
        super().__init__(message)
        self.status = status


def cached_episodes(
    episodes: List[Dict[str, Any]], next_after: Optional[int], looked: FeedCheck, show_image: str
) -> Dict[str, Any]:
    """What a followed show keeps of its feed: its first episodes, and where the
    rest of the feed picks up after them (#250). Past a list cut here the count
    is of episodes, which can only fall short of the entries they came from, so
    the page that follows may repeat a few the list has but never skips one.

    It also keeps what tells the next read whether the feed has changed: the
    validators the feed sent, and a digest of the page for feeds that send
    none, so an unchanged feed is neither parsed nor saved again.

    `show_image` is the artwork the feed gives the show. A cache without it was
    kept before the subscription took its artwork from the feed, and is read
    once more in full so that subscription gets it."""
    kept = episodes[:CACHED_EPISODES]
    return {
        "fetched_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "episodes": kept,
        "next": len(kept) if len(episodes) > len(kept) else next_after,
        "validators": looked.validators,
        "digest": digest(looked.page.xml) if looked.page else None,
        "show_image": show_image,
    }


def digest(xml: bytes) -> str:
    return hashlib.sha1(xml, usedforsecurity=False).hexdigest()


def subscription_by_id(metadata: LibraryMetadata, feed_id: str) -> Optional[Dict[str, Any]]:
    for sub in metadata.podcast_subscriptions:
        if isinstance(sub, dict) and sub.get("id") == feed_id:
            return sub
    return None


def subscription_for_feed(metadata: LibraryMetadata, rss_url: str) -> Optional[Dict[str, Any]]:
    for sub in metadata.podcast_subscriptions:
        if isinstance(sub, dict) and sub.get("rss_url") == rss_url:
            return sub
    return None


def subscribe(rss_url: str, *, title: str = "", author: str = "", image_url: str = "",
              itunes_collection_id: str = "") -> Dict[str, Any]:
    """Follow the show at ``rss_url``, replacing any subscription to the same feed; the new subscription.

    The feed is read first: what it says about the show wins over the guesses
    passed in, except an image it does not have. SubscriptionError when the
    URL is not a public http(s) URL, the feed cannot be read, or there is no
    library.
    """
    from shared.presence.realtime import emit_to_user
    from shared.collection.user_cores import ensure_library_metadata

    rss_url = (rss_url or "").strip()
    if not rss_url:
        raise SubscriptionError("rss_url required")
    try:
        assert_safe_http_url(rss_url)
    except ValueError as exc:
        raise SubscriptionError(str(exc)) from exc
    if not ensure_library_metadata()[1]:
        raise SubscriptionError("Library not loaded", 404)
    try:
        looked = check_feed(rss_url)
        show, episodes = parse_feed(looked.page.xml, rss_url)
    except Exception as exc:
        logger.warning("Podcast subscribe fetch failed: %s", exc)
        raise SubscriptionError(f"Could not load feed: {exc}") from exc

    subscription_id = str(uuid.uuid4())
    sub = PodcastSubscription(
        id=subscription_id,
        title=title.strip() or show["title"] or "Podcast",
        author=author.strip() or show["author"] or "",
        rss_url=rss_url,
        image_url=show["image_url"] or image_url.strip() or None,
        itunes_collection_id=itunes_collection_id.strip() or None,
    ).to_dict()
    kept = cached_episodes(episodes, looked.page.next, looked, show["image_url"])
    with coordinated():
        # Fetching the feed can yield to another writer. Edit the model at the
        # current revision, and publish the subscription and its cache together.
        lib, metadata = ensure_library_metadata()
        if not metadata:
            raise SubscriptionError("Library not loaded", 404)
        others = [value for value in metadata.podcast_subscriptions
                  if isinstance(value, dict) and value.get("rss_url") != rss_url]
        lib.require_saved(metadata=replace(metadata, podcast_subscriptions=[*others, sub],
                                           podcast_episode_cache={**metadata.podcast_episode_cache, subscription_id: kept}))
    checked[subscription_id] = time.monotonic()
    emit_to_user("library_updated")
    return sub


def unsubscribe(feed_id: str) -> None:
    """Stop following a show and drop what it kept of its feed. SubscriptionError(404) when not followed."""
    from shared.presence.realtime import emit_to_user
    from shared.collection.user_cores import ensure_library_metadata

    with coordinated():
        lib, metadata = ensure_library_metadata()
        if not metadata:
            raise SubscriptionError("Library not loaded", 404)
        if subscription_by_id(metadata, feed_id) is None:
            raise SubscriptionError("Not found", 404)
        subscriptions = [sub for sub in metadata.podcast_subscriptions
                         if not (isinstance(sub, dict) and sub.get("id") == feed_id)]
        kept = metadata.podcast_episode_cache.copy()
        kept.pop(feed_id, None)
        lib.require_saved(metadata=replace(metadata, podcast_subscriptions=subscriptions, podcast_episode_cache=kept))
    checked.pop(feed_id, None)
    emit_to_user("library_updated")
