"""Compose show Pages from the same feed reads the existing clients use."""

from __future__ import annotations

from shared import pages
from shared.main.podcasts import episodes as podcast_episodes, subscriptions as podcast_subscriptions
from shared.main.pages import cards
from shared.main.refs import show_feed, show_ref
from shared.refs import Ref


def _subscription(feed_id: str | None, feed_url: str):
    from shared.collection.user_cores import ensure_library_metadata

    _, metadata = ensure_library_metadata()
    if not metadata:
        return None
    if feed_id:
        return podcast_subscriptions.subscription_by_id(metadata, feed_id)
    return podcast_subscriptions.subscription_for_feed(metadata, feed_url)


def _cursor(params: pages.Params) -> int:
    try:
        after = int(params.get("cursor") or 0)
    except ValueError:
        raise pages.PageUnavailable("Invalid cursor", 400) from None
    if after < 0:
        raise pages.PageUnavailable("Invalid cursor", 400)
    return after


def _build(rss_url: str, subscription, params: pages.Params) -> dict:
    after = _cursor(params)
    if subscription and not after:
        flags = ("1", "true", "yes")
        body, status = podcast_episodes.subscription_episodes(
            subscription["id"], cached=params.get("cached") in flags, refresh=params.get("refresh") in flags
        )
        show = body.get("subscription") or subscription
    else:
        body, status = podcast_episodes.feed_by_url(rss_url, after)
        show = body.get("show") or {}
    if status != 200:
        raise pages.PageUnavailable(body["error"], status)
    title = show.get("title") or rss_url
    try:
        ref = show_ref(rss_url)
    except ValueError:
        ref = None
    head = pages.header(title, subtitle=show.get("author") or None,
                        artwork=cards.remote_artwork(show.get("image_url")),
                        actions=("unsubscribe" if subscription else "subscribe",) if ref else ())
    rows = [cards.episode(row, rss_url) for row in body.get("episodes") or []]
    result = pages.page("show", title, [pages.section("episodes", "rows", [card for card in rows if card])],
                        ref=ref, header=head, cursor=str(body["next"]) if body.get("next") else None)
    details = {"feed": rss_url}
    if subscription:
        details["subscription_id"] = str(subscription["id"])
        if directory := subscription.get("itunes_collection_id"):
            details["directory_id"] = str(directory)
    if "changed" in body:
        details["changed"] = body["changed"]
    return {**result, "show": details}


def show_page(ref: Ref, params: pages.Params) -> dict:
    rss_url = show_feed(ref.id)
    if rss_url is None:
        raise pages.PageUnavailable("Unknown show")
    return _build(rss_url, _subscription(None, rss_url), params)


def named_show(params: pages.Params) -> dict:
    feed_id = (params.get("subscription") or "").strip()
    rss_url = (params.get("feed") or "").strip()
    sub = _subscription(feed_id or None, rss_url)
    if feed_id and not sub:
        raise pages.PageUnavailable("Unknown feed")
    return _build((sub.get("rss_url") or "").strip() if sub else rss_url, sub, params)
