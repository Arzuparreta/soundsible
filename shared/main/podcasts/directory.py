"""Read the public podcast directory for both legacy routes and Pages."""

from __future__ import annotations

import logging
import re
import unicodedata
from urllib.parse import urlsplit

import requests

from shared.main.podcasts.regions import PODCAST_COUNTRIES
from shared.main.listening.discovery_intelligence import load_discovery_settings
from shared.memo import Memo
from shared.main.listening.discovery_common import (
    _APPLE_PODCAST_TOP,
    _HTTP_HEADERS_ITUNES,
    _HTTP_HEADERS_RSS,
    _ITUNES_LOOKUP,
    _ITUNES_SEARCH,
    _ITUNES_TOP_FALLBACK_TERMS,
    _LOOKUP_CHUNK,
    _apple_artwork,
    _podcast_row_from_itunes_search,
)

logger = logging.getLogger(__name__)

_PODCAST_TOP_TTL_SEC = 90
#: Bounded and single-flighted, unlike the module dict this replaced.
_podcast_top_memo: Memo[list] = Memo(ttl_sec=_PODCAST_TOP_TTL_SEC, maxsize=64, negative_ttl_sec=15)


class DirectoryUnavailable(Exception):
    """The provider could not supply a result."""


def search(q: str, country: str, limit: int) -> list[dict]:
    try:
        resp = requests.get(
            _ITUNES_SEARCH,
            params={
                "term": q,
                "country": country,
                "media": "podcast",
                "entity": "podcast",
                "limit": limit,
            },
            timeout=20,
            headers=_HTTP_HEADERS_ITUNES,
        )
        resp.raise_for_status()
        data = resp.json()
        results = []
        for item in data.get("results") or []:
            row = _podcast_row_from_itunes_search(item)
            if row:
                results.append(row)
        return results
    except Exception as exc:
        logger.warning("iTunes podcast search failed: %s", exc)
        raise DirectoryUnavailable from exc


def _country_code(raw: str | None) -> str:
    c = (raw or "us").strip().lower()
    if c in PODCAST_COUNTRIES:
        return c
    return "us"


def country_for(override: str | None) -> str:
    return _country_code(override or load_discovery_settings().get("podcast_country"))


def _chart_genres(item: dict) -> list[dict]:
    return [{"id": str(g["genreId"]), "name": str(g["name"])}
            for g in item.get("genres", []) if isinstance(g, dict) and g.get("genreId") and g.get("name")]


def _extract_top_podcast_chart(data: object) -> list[dict]:
    if not isinstance(data, dict):
        return []
    feed = data.get("feed")
    results = None
    if isinstance(feed, dict):
        results = feed.get("results")
    if results is None:
        results = data.get("results")
    if not isinstance(results, list):
        return []
    out: list[dict] = []
    for item in results:
        if not isinstance(item, dict):
            continue
        cid = item.get("id")
        if cid is None:
            cid = item.get("collectionId")
        if cid is None:
            continue
        try:
            cid_str = str(int(cid))
        except (TypeError, ValueError):
            cid_str = str(cid).strip()
            if not cid_str:
                continue
        name = (item.get("name") or item.get("collectionName") or "").strip() or "Podcast"
        author = (item.get("artistName") or "").strip()
        img = _apple_artwork(item)
        out.append(
            {
                "itunes_collection_id": cid_str,
                "title": name,
                "genres": _chart_genres(item),
                "author": author,
                "image_url": img,
            }
        )
    return out


def _lookup_feed_urls(collection_ids: list[str], country: str = "us", *, strict: bool = False) -> dict[str, str]:
    mapping: dict[str, str] = {}
    for i in range(0, len(collection_ids), _LOOKUP_CHUNK):
        part = [x for x in collection_ids[i : i + _LOOKUP_CHUNK] if x]
        if not part:
            continue
        try:
            resp = requests.get(
                _ITUNES_LOOKUP,
                params={"id": ",".join(part), "entity": "podcast", "country": country},
                timeout=20,
                headers=_HTTP_HEADERS_ITUNES,
            )
            resp.raise_for_status()
            payload = resp.json()
        except Exception as exc:
            logger.warning("iTunes podcast lookup failed: %s", exc)
            if strict:
                raise
            continue
        for row in payload.get("results") or []:
            if not isinstance(row, dict):
                continue
            if row.get("kind") != "podcast":
                continue
            cid = row.get("collectionId")
            if cid is None:
                continue
            try:
                cid_str = str(int(cid))
            except (TypeError, ValueError):
                continue
            feed = (row.get("feedUrl") or "").strip()
            if feed:
                mapping[cid_str] = feed
    return mapping


def _top_podcasts_from_rss_chart(country: str, limit: int, explicit_seg: str) -> list[dict]:
    url = _APPLE_PODCAST_TOP.format(country=country, limit=limit, explicit=explicit_seg)
    resp = requests.get(url, timeout=25, headers=_HTTP_HEADERS_RSS)
    resp.raise_for_status()
    chart_data = resp.json()
    if explicit_seg == "non-explicit":
        chart_data["feed"]["results"] = [r for r in chart_data.get("feed", {}).get("results", [])
                                         if str(r.get("contentAdvisoryRating", "")).lower() not in ("explicit", "explict")]
    rows = _extract_top_podcast_chart(chart_data)
    if not rows:
        return []

    ids = [r["itunes_collection_id"] for r in rows]
    feeds = _lookup_feed_urls(ids, country)

    results: list[dict] = []
    for r in rows:
        cid = r["itunes_collection_id"]
        feed = feeds.get(cid)
        if not feed:
            continue
        results.append(
            {
                "itunes_collection_id": cid,
                "title": r["title"],
                "genres": r["genres"],
                "author": r["author"],
                "feed_url": feed,
                "image_url": r["image_url"],
            }
        )
    return results


def _top_podcasts_itunes_search_fallback(country: str, limit: int, allow_explicit: bool) -> list[dict]:
    """When rss.itunes.apple.com is down (503, etc.), build a discovery list from Search API (includes feedUrl)."""
    explicit = "Yes" if allow_explicit else "No"
    per_term = max(8, min(25, (limit + len(_ITUNES_TOP_FALLBACK_TERMS) - 1) // len(_ITUNES_TOP_FALLBACK_TERMS)))
    seen: set[str] = set()
    out: list[dict] = []

    for term in _ITUNES_TOP_FALLBACK_TERMS:
        if len(out) >= limit:
            break
        try:
            resp = requests.get(
                _ITUNES_SEARCH,
                params={
                    "term": term,
                    "media": "podcast",
                    "entity": "podcast",
                    "country": country,
                    "limit": per_term,
                    "explicit": explicit,
                },
                timeout=20,
                headers=_HTTP_HEADERS_ITUNES,
            )
            resp.raise_for_status()
            data = resp.json()
        except Exception as exc:
            logger.warning("iTunes search fallback term=%r failed: %s", term, exc)
            continue

        for r in data.get("results") or []:
            if len(out) >= limit:
                break
            row = _podcast_row_from_itunes_search(r)
            if not row:
                continue
            cid = row["itunes_collection_id"]
            if cid in seen:
                continue
            seen.add(cid)
            out.append(row)

    return out[:limit]


def exploration(country: str, limit: int, explicit_seg: str) -> list[dict]:
    cache_key = f"{country}:{limit}:{explicit_seg}"

    def build() -> list[dict]:
        try:
            results = _top_podcasts_from_rss_chart(country, limit, explicit_seg)
        except Exception as exc:
            logger.info("Podcast top chart RSS unavailable (%s); using iTunes search mix.", exc)
            results = []
        if not results:
            results = _top_podcasts_itunes_search_fallback(
                country,
                limit,
                explicit_seg == "explicit",
            )
        return results

    # `Memo` rather than a module dict: this used to keep one entry per
    # (country, limit, explicit) combination forever, and an empty result was
    # simply not stored, so a failing chart was re-fetched on every request.
    return _podcast_top_memo.resolve(cache_key, build)


def top_shows(country: str, limit: int, explicit_seg: str = "explicit") -> list[dict]:
    try:
        results = _podcast_top_memo.resolve(
            f"chart:{country}:{limit}:{explicit_seg}",
            lambda: _top_podcasts_from_rss_chart(country, limit, explicit_seg),
        )
    except Exception as exc:
        raise DirectoryUnavailable from exc
    if not results:
        raise DirectoryUnavailable
    return results


_episode_chart_memo: Memo[list] = Memo(ttl_sec=90, maxsize=64, negative_ttl_sec=15)
_episode_lookup_memo: Memo[list] = Memo(ttl_sec=90, maxsize=64, negative_ttl_sec=15)


def _top_episodes(country: str, limit: int) -> list[dict]:
    url = f"https://rss.marketingtools.apple.com/api/v2/{country}/podcasts/top/{limit}/podcast-episodes.json"
    resp = requests.get(url, timeout=25, headers=_HTTP_HEADERS_RSS)
    resp.raise_for_status()
    rows = []
    for item in resp.json().get("feed", {}).get("results", []):
        # The episode ID cannot be looked up directly. Its Apple link identifies
        # the parent show, whose lookup supplies the feed and episode audio.
        link = urlsplit(item.get("url") or "")
        match = re.search(r"/id(\d+)$", link.path)
        if link.hostname != "podcasts.apple.com" or not match or not str(item.get("id", "")).isdigit():
            continue
        rows.append({"episode_id": str(item["id"]), "itunes_collection_id": match[1],
                     "title": item.get("name") or "Podcast", "author": item.get("artistName") or "",
                     "image_url": _apple_artwork(item), "genres": _chart_genres(item)})
    feeds = _lookup_feed_urls(list(dict.fromkeys(r["itunes_collection_id"] for r in rows)), country, strict=True)
    return [dict(row, feed_url=feeds[row["itunes_collection_id"]]) for row in rows
            if row["itunes_collection_id"] in feeds]


def top_episodes(country: str, limit: int) -> list[dict]:
    try:
        return _episode_chart_memo.resolve(f"{country}:{limit}", lambda: _top_episodes(country, limit))
    except Exception as exc:
        logger.info("Podcast episode chart unavailable: %s", exc)
        raise DirectoryUnavailable from exc


def valid_episode_ids(show_id: str, episode_id: str) -> bool:
    return all(re.fullmatch(r"[0-9]{1,20}", ident) for ident in (show_id, episode_id))


def lookup_episode(country: str, show_id: str, episode_id: str) -> dict | None:
    if country not in PODCAST_COUNTRIES or not valid_episode_ids(show_id, episode_id):
        raise ValueError("Invalid podcast episode")

    def lookup():
        resp = requests.get(_ITUNES_LOOKUP, params={"id": show_id, "country": country,
                            "entity": "podcastEpisode", "limit": 200}, timeout=20, headers=_HTTP_HEADERS_ITUNES)
        resp.raise_for_status()
        return resp.json().get("results") or []

    try:
        rows = _episode_lookup_memo.resolve(f"{country}:{show_id}", lookup)
        show = next((r for r in rows if r.get("kind") == "podcast" and str(r.get("collectionId")) == show_id), {})
        row = next((r for r in rows if r.get("kind") == "podcast-episode"
                    and str(r.get("trackId")) == episode_id and str(r.get("collectionId")) == show_id
                    and r.get("episodeContentType") == "audio" and r.get("episodeUrl")), None)
        if not row:
            return None
        return {
            "show_title": show.get("collectionName") or row.get("collectionName"),
            "feed_url": show.get("feedUrl") or row.get("feedUrl"),
            "episode": {
                "guid": row.get("episodeGuid") or episode_id,
                "title": row.get("trackName"),
                "enclosure_url": row["episodeUrl"],
                "published": row.get("releaseDate"),
                "duration_sec": (row.get("trackTimeMillis") or 0) / 1000,
                "image": _apple_artwork(row) or None,
            },
        }
    except Exception as exc:
        logger.info("Podcast episode lookup unavailable: %s", exc)
        raise DirectoryUnavailable from exc


def prefer_followed(followed: list[dict], rows: list[dict]) -> list[dict]:
    by_feed = {row["feed_url"]: row for row in followed}
    by_id = {str(row["itunes_collection_id"]): row for row in followed if row.get("itunes_collection_id")}
    return [
        {**row, **(by_feed.get(row["feed_url"]) or by_id.get(str(row.get("itunes_collection_id"))) or {})}
        for row in rows
    ]


def _search_text(text: str) -> str:
    # Same compatibility forms, accent and letter folds as the web library's search.
    decomposed = unicodedata.normalize("NFKD", text)
    unaccented = re.sub(r"([A-Za-z\u0370-\u03ff])[\u0300-\u036f]+", r"\1", decomposed)
    return " ".join(unaccented.lower().translate(_CHAR_FOLDS).split())


_CHAR_FOLDS = str.maketrans({"ø": "o", "ł": "l", "đ": "d", "æ": "ae", "œ": "oe", "ß": "ss", "ς": "σ"})


def merge_search(followed: list[dict], rows: list[dict], query: str) -> list[dict]:
    """Local matches first, then directory rank, with followed identity on either match."""
    term = _search_text(query)
    matches = [
        row for row in followed
        if any(term in _search_text(row.get(field) or "") for field in ("title", "author"))
    ]
    seen_feeds = set()
    seen_ids = set()
    results = []
    for row in matches + prefer_followed(followed, rows):
        feed, directory_id = row["feed_url"], str(row.get("itunes_collection_id") or "")
        if feed in seen_feeds or (directory_id and directory_id in seen_ids):
            continue
        seen_feeds.add(feed)
        if directory_id:
            seen_ids.add(directory_id)
        results.append(row)
    return results
