"""Compose the Podcasts screen and resolve a chart card on demand."""

from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor

from shared import pages
from shared.main.pages import cards
from shared.main.podcasts import directory
from shared.main.podcasts.regions import PODCAST_COUNTRIES
from shared.main.refs import podcast_chart_episode, podcast_chart_episode_ref
from shared.refs import Ref
from shared.url_utils import assert_safe_http_url

_LIMIT = 20  # The web charts and search use the same limit and chart cache keys.
_CHART_EXECUTOR = ThreadPoolExecutor(max_workers=4, thread_name_prefix="soundsible-podcast-chart")


def _subscriptions() -> list[dict]:
    from shared.collection.user_cores import ensure_library_metadata

    _, metadata = ensure_library_metadata()
    return [
        {**sub, "feed_url": sub["rss_url"], "subscribed": True}
        for sub in metadata.podcast_subscriptions if isinstance(sub, dict) and sub.get("rss_url")
    ] if metadata else []


def _show(row: dict) -> dict | None:
    feed = row["feed_url"]
    try:
        assert_safe_http_url(feed)
    except ValueError:
        return None
    return cards.show(feed, row.get("title") or "", author=row.get("author") or "",
                      image=row.get("image_url"), subscribed=row.get("subscribed", False))


def _chart_card(country: str, row: dict) -> dict | None:
    show_id, episode_id = row["itunes_collection_id"], row["episode_id"]
    if not directory.valid_episode_ids(show_id, episode_id):
        return None
    ref = podcast_chart_episode_ref(country, show_id, episode_id)
    return pages.card(ref, row["title"], subtitle=row.get("author"), artwork=cards.remote_artwork(row.get("image_url")),
                      actions=("open",))


def build(params: pages.Params) -> dict:
    country = directory.country_for(params.get("country"))
    query = (params.get("q") or "").strip()[:500]
    genre = params.get("genre")
    followed = _subscriptions()
    unavailable = []
    sections = []
    genres = {}

    def read(section_id, get):
        try:
            return get()
        except directory.DirectoryUnavailable:
            unavailable.append(section_id)
            return []

    if query:
        results = read("search", lambda: directory.search(query, country, _LIMIT))
        shows = directory.merge_search(followed, results, query)
        sections.append(pages.section("search", "rows", [card for row in shows if (card := _show(row))]))
    else:
        sections.append(pages.section("followed", "rail", [card for row in followed if (card := _show(row))],
                                      title=pages.message("main", "podcasts.yourShows")))
        # Both Apple charts can be fetched independently. No account data is read by this worker.
        episodes = _CHART_EXECUTOR.submit(directory.top_episodes, country, _LIMIT)
        top_shows = read("top_shows", lambda: directory.top_shows(country, _LIMIT))
        top_episodes = read("top_episodes", episodes.result)
        genres = {tag["id"]: tag for row in top_shows + top_episodes for tag in row.get("genres", [])}
        top_shows = directory.prefer_followed(followed, top_shows)
        sections.extend([
            pages.section("top_shows", "grid", [
                card for row in top_shows if _matches_genre(row, genre) and (card := _show(row))
            ], title=pages.message("main", "podcasts.topCountry", country=country)),
            pages.section("top_episodes", "rows", [
                card for row in top_episodes if _matches_genre(row, genre) and (card := _chart_card(country, row))
            ], title=pages.message("main", "podcasts.topEpisodes", country=country)),
        ])
    return {
        **pages.page("podcasts", None, sections, partial=bool(unavailable)),
        "podcasts": {"country": country, "countries": sorted(PODCAST_COUNTRIES),
                     "genres": sorted(genres.values(), key=lambda tag: tag["name"].casefold()),
                     "unavailable": unavailable},
    }


def _matches_genre(row: dict, genre: str | None) -> bool:
    return not genre or any(tag["id"] == genre for tag in row.get("genres", []))


def episode(ref: Ref, params: pages.Params) -> dict:
    target = podcast_chart_episode(ref.id)
    if not target:
        raise pages.PageUnavailable("Unknown chart episode")
    country, show_id, episode_id = target
    try:
        details = directory.lookup_episode(country, show_id, episode_id)
    except directory.DirectoryUnavailable as exc:
        raise pages.PageUnavailable("Directory unreachable", 502) from exc
    if not details:
        raise pages.PageUnavailable("Episode unavailable")

    row = details["episode"]
    feed = details["feed_url"]
    try:
        assert_safe_http_url(row["enclosure_url"])
        if feed:
            assert_safe_http_url(feed)
    except ValueError as exc:
        raise pages.PageUnavailable("Episode unavailable") from exc
    card = cards.episode(row, feed)
    if not card or not card["playable"]:
        raise pages.PageUnavailable("Episode unavailable")
    title = details["show_title"]
    card["subtitle"] = title or None
    return pages.page("podcast_chart_episode", title, [pages.section("episodes", "rows", [card])], ref=ref)
