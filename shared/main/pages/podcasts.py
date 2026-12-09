"""The podcast show Page: a feed's show and its episodes (`podcast_rss`).

A `show` Ref names a feed the engine signed (`shared/main/refs.py`), so only a
feed the engine itself listed is ever fetched. A long feed comes a page at a
time: `cursor` is the feed position `podcast_rss.fetch_feed_body` returns as
`next`, handed back as `?cursor=`.
"""

from __future__ import annotations

from shared import pages
from shared.main.pages import cards
from shared.main.podcast_rss import assert_safe_http_url, fetch_feed_body, parse_feed
from shared.main.refs import show_feed
from shared.refs import Ref


def subscribed_feeds() -> set[str]:
    """The feeds this account follows."""
    from shared.user_cores import get_library

    lib = get_library()
    lib.refresh_if_stale()
    subscriptions = getattr(lib.metadata, "podcast_subscriptions", None) or []
    return {sub["rss_url"] for sub in subscriptions if isinstance(sub, dict) and sub.get("rss_url")}


def show_page(ref: Ref, params: pages.Params) -> dict:
    rss_url = show_feed(ref.id)
    if rss_url is None:
        raise pages.PageUnavailable("Unknown show")
    try:
        after = int(params.get("cursor") or 0)
    except ValueError:
        raise pages.PageUnavailable("Invalid cursor", 400) from None
    if after < 0:
        raise pages.PageUnavailable("Invalid cursor", 400)
    try:
        assert_safe_http_url(rss_url)
        feed = fetch_feed_body(rss_url, after)
        show, episodes = parse_feed(feed.xml, rss_url)
    except Exception as exc:
        raise pages.PageUnavailable(f"The feed could not be read: {exc}", 502) from exc
    title = show.get("title") or rss_url
    subscribed = rss_url in subscribed_feeds()
    found = [cards.episode(row, rss_url) for row in episodes]
    head = pages.header(title, subtitle=show.get("author") or None,
                        artwork=cards.remote_artwork(show.get("image_url")),
                        actions=("unsubscribe" if subscribed else "subscribe",))
    return pages.page("show", title, [pages.section("episodes", "rows", [card for card in found if card])],
                      ref=ref, header=head, cursor=str(feed.next) if feed.next else None)
