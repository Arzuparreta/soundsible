"""The search Page: catalog search (`catalog_search.search`) as titled sections of cards.

The ranking, the top result and the order of the sections are the search
service's; this module only draws them as a Page, with the account's own songs
as collection items (`Collection.annotate_catalog`).

A client may ask twice at once: `stage=quick` answers with the library and what
earlier searches left, `partial` while anything is missing, and the same request
without it answers in full from the provider requests the first one started.
"""

from __future__ import annotations

import logging
import re

from shared import pages
from shared.acquisition import youtube_lookup
from shared.downloader.youtube.ids import thumbnail_url, watch_url
from shared.music_identity import youtube_music_metadata
from shared.main.catalog import search as catalog_search
from shared.main.pages import cards

MIN_QUERY = 2
_LIMIT = 36
_YOUTUBE_LIMIT = 20
_VIDEO_ID = re.compile(r"[A-Za-z0-9_-]{11}")
logger = logging.getLogger(__name__)

# The search service's section ids, and the Messages that title them.
_TITLES = {
    "top": "search.topResultSection",
    "songs": "search.tabSongs",
    "artists": "search.tabArtists",
    "albums": "search.tabAlbums",
}


def build(params: pages.Params) -> dict:
    mode = params.get("mode", "music")
    if mode in {"youtube", "youtube_video"}:
        return _youtube(params.get("q", "").strip(), exact=mode == "youtube_video")
    if mode != "music":
        raise pages.PageUnavailable("Unknown search mode", 400)
    query = catalog_search.clean(params.get("q", ""))
    if len(query) < MIN_QUERY:
        return pages.page("search", query, [])
    body, _ = catalog_search.search(query, {"all"}, _LIMIT, quick=params.get("stage") == "quick")
    body = cards.with_account(body)
    rows = {row["id"]: row for row in body.get("items") or []}
    sections = []
    for spec in body.get("sections") or []:
        if spec["id"] not in _TITLES:
            continue
        members = [cards.search_row(rows[item_id]) for item_id in spec.get("item_ids") or [] if item_id in rows]
        members = [card for card in members if card]
        dropped = len(spec.get("item_ids") or []) - len(members)
        sections.append(pages.section(
            spec["id"], spec.get("layout") or "rows", members,
            title=pages.message("main", _TITLES[spec["id"]]),
            total=(spec.get("total") or 0) - dropped,
        ))
    result = pages.page("search", query, sections, partial=bool(body.get("partial_failures")))
    if interpreted := body.get("interpreted_as"):
        result["catalog"] = {"interpreted_as": str(interpreted)}
    return result


def _youtube_rows(query: str, *, exact: bool) -> list[dict]:
    from shared.acquisition.download_pump import get_downloader

    if exact:
        # Only send a validated ID to the extractor, and reject provider redirects
        # or cached results for a different video.
        row = youtube_lookup.peek(get_downloader, query, query)
        if row and row.get("id") != query:
            raise pages.PageUnavailable("YouTube returned a different video", 502)
        return [row] if row else []
    try:
        rows = youtube_lookup.search(get_downloader, query, limit=_YOUTUBE_LIMIT, use_ytmusic=False, enrich=True)
        if rows:
            return rows
    except Exception:
        logger.info("YouTube search failed; trying YouTube Music", exc_info=True)
    return youtube_lookup.search(get_downloader, query, limit=_YOUTUBE_LIMIT, use_ytmusic=True, enrich=False)


def _youtube(query: str, *, exact: bool) -> dict:
    if exact and not _VIDEO_ID.fullmatch(query):
        raise pages.PageUnavailable("Invalid YouTube video ID", 400)
    if not exact and len(query) < MIN_QUERY:
        return pages.page("search", query, [])
    if len(query) > 240:
        raise pages.PageUnavailable("Search query is too long", 400)
    try:
        rows = _youtube_rows(query, exact=exact)
    except pages.PageUnavailable:
        raise
    except Exception as exc:
        logger.warning("YouTube lookup failed", exc_info=True)
        raise pages.PageUnavailable("YouTube lookup failed", 502) from exc

    if exact and not rows:
        # The video's identity still allows playback when metadata is unavailable.
        rows = [{"id": query, "title": query, "channel": "YouTube"}]

    results = {}
    for row in rows:
        video_id = str(row.get("id") or "")
        if not _VIDEO_ID.fullmatch(video_id) or video_id in results:
            continue
        metadata = youtube_music_metadata(row)
        card = cards.song({
            "id": f"youtube:{video_id}",
            "type": "track",
            "source": "youtube",
            "title": metadata["title"],
            "artist": metadata["artist"],
            "duration": row.get("duration"),
            "cover": row.get("thumbnail") or thumbnail_url(video_id),
            "attribution_url": watch_url(video_id),
            "external_ids": {"youtube_id": video_id},
            "raw": {"playback_source_kind": metadata["playback_source_kind"]},
        })
        if card:
            results[video_id] = card
    section = pages.section(
        "youtube_video" if exact else "youtube",
        "rows",
        list(results.values()),
        title=pages.message("main", "search.ytDirectSection" if exact else "search.ytResultsSection"),
    )
    return pages.page("search", query, [section])
