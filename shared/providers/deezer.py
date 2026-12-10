"""The one client for Deezer's public API.

Deezer is metadata only — it is how the catalog and discovery views browse, and
it never supplies audio. Two independent clients had grown for it, in
`routes/catalog.py` and `routes/discovery.py`, with different timeouts,
different User-Agents, and only one of them caching. A cache-missing artist page
fired five uncached calls, and every call opened a new TCP+TLS connection
because nothing in `shared/api/` used a session — the same cost
`shared/media/preview_cache.py` documents as ~330 ms versus ~90 ms pooled.

This module is that client: one pooled session, one bounded cache with
single-flight, one timeout policy.
"""

from __future__ import annotations

import logging
import re
import threading
import time
from typing import Any, Optional

import requests
from requests.adapters import HTTPAdapter

from shared.memo import Memo

logger = logging.getLogger(__name__)

HOST = "https://api.deezer.com"
USER_AGENT = "Soundsible/1.0"

#: Deezer is a browse surface: catalogues move slowly and a stale artist page
#: costs nothing, while a re-fetch costs a round trip on every navigation.
DEFAULT_TTL_SEC = 600
#: Distinct paths kept. Keys are path+params, so this bounds what an instance
#: accumulates across every artist and album anyone ever opens.
MAX_ENTRIES = 512
DEFAULT_TIMEOUT_SEC = 8
RELATED_ARTIST_LIMIT = 20
MAX_RELATED_ARTIST_LIMIT = 50

_session_lock = threading.Lock()
_session: Optional[requests.Session] = None
#: Deezer requests fan out (profile, top tracks, releases, related in parallel),
#: so the pool has to hold more than one.
_POOL_MAXSIZE = 16

_memo: Memo[dict] = Memo(ttl_sec=DEFAULT_TTL_SEC, maxsize=MAX_ENTRIES)

#: Deezer answers a burst past its quota (about 50 requests in five seconds)
#: with HTTP 200 and this error code in the body. The window is short, so it is
#: waited out rather than handed on as an empty answer — which the cache would
#: then have kept for ten minutes.
QUOTA_ERROR_CODE = 4
_QUOTA_RETRIES = 3
_QUOTA_BACKOFF_SEC = 1.5


class DeezerResponseError(ValueError):
    """An upstream error payload rather than a successful listing."""


class DeezerQuotaError(RuntimeError):
    """Deezer kept refusing for quota after every retry."""


def session() -> requests.Session:
    """The shared session every Deezer call goes through."""
    global _session
    if _session is not None:
        return _session
    with _session_lock:
        if _session is None:
            built = requests.Session()
            adapter = HTTPAdapter(pool_connections=4, pool_maxsize=_POOL_MAXSIZE)
            built.mount("https://", adapter)
            built.headers["User-Agent"] = USER_AGENT
            _session = built
    return _session


def _cache_key(path: str, params: dict[str, Any]) -> str:
    ordered = tuple(sorted((str(k), str(v)) for k, v in params.items()))
    return f"{path}?{ordered}"


def get(
    path: str,
    params: dict[str, Any] | None = None,
    *,
    timeout: float = DEFAULT_TIMEOUT_SEC,
    ttl_sec: Optional[float] = None,
    use_cache: bool = True,
) -> dict[str, Any]:
    """GET a Deezer path, returning its JSON object (`{}` when it isn't one).

    Cached and single-flighted by default: N concurrent requests for the same
    artist collapse onto one upstream call instead of N.

    Raises whatever `requests` raises; callers decide what a failed browse means
    for their view.
    """
    params = params or {}
    key = _cache_key(path, params)

    def fetch() -> dict[str, Any]:
        deadline = time.monotonic() + timeout
        for attempt in range(_QUOTA_RETRIES + 1):
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                break
            response = session().get(f"{HOST}/{path}", params=params, timeout=remaining)
            response.raise_for_status()
            data = response.json()
            data = data if isinstance(data, dict) else {}
            error = data.get("error") if isinstance(data.get("error"), dict) else None
            if not error or error.get("code") != QUOTA_ERROR_CODE:
                return data
            if attempt < _QUOTA_RETRIES:
                delay = _QUOTA_BACKOFF_SEC * (attempt + 1)
                if time.monotonic() + delay >= deadline:
                    break
                time.sleep(delay)
        logger.info("Deezer quota still exceeded after %d retries for %s", _QUOTA_RETRIES, path)
        raise DeezerQuotaError(path)

    if not use_cache:
        return fetch()

    return _memo.resolve(key, fetch, ttl_sec=ttl_sec, wait_timeout_sec=timeout)


def rows(path: str, params: dict[str, Any] | None = None, **kwargs: Any) -> list[dict[str, Any]]:
    """The `data` list from a Deezer response, or an empty list."""
    data = get(path, params, **kwargs)
    if data.get("error"):
        raise DeezerResponseError(path)
    listed = data.get("data")
    return [row for row in listed if isinstance(row, dict)] if isinstance(listed, list) else []


def search_tracks(query: str, limit: int, *, timeout: float = DEFAULT_TIMEOUT_SEC) -> list[dict[str, Any]]:
    return rows("search", {"q": query, "limit": min(limit, 25)}, timeout=timeout)


def search_tracks_page(
    query: str,
    *,
    limit: int = 100,
    index: int = 0,
    timeout: float = DEFAULT_TIMEOUT_SEC,
) -> dict[str, Any]:
    """Paginated Deezer track search returning the full JSON object (`data`, `total`, `next`)."""
    data = get(
        "search/track",
        {"q": query, "limit": min(max(limit, 1), 100), "index": max(index, 0)},
        timeout=timeout,
    )
    if data.get("error"):
        raise DeezerResponseError("search/track")
    return data


def search_albums(query: str, limit: int = 10, *, timeout: float = DEFAULT_TIMEOUT_SEC) -> list[dict[str, Any]]:
    return rows("search/album", {"q": query, "limit": min(limit, 10)}, timeout=timeout)


def search_artists(query: str, *, timeout: float = DEFAULT_TIMEOUT_SEC) -> list[dict[str, Any]]:
    return rows("search/artist", {"q": query, "limit": 25}, timeout=timeout)


def _id(value: str) -> str:
    if not value.isascii() or not value.isdigit():
        raise ValueError("Invalid Deezer ID")
    return value


def artist(artist_id: str) -> dict[str, Any]:
    return get(f"artist/{_id(artist_id)}")


def track(track_id: str) -> dict[str, Any]:
    return get(f"track/{_id(track_id)}")


def album(album_id: str, *, timeout: float = DEFAULT_TIMEOUT_SEC) -> dict[str, Any]:
    return get(f"album/{_id(album_id)}", timeout=timeout)


def album_tracks(album_id: str, *, index: int = 0, timeout: float = DEFAULT_TIMEOUT_SEC) -> dict[str, Any]:
    # The first page also supplies popularity evidence for Search. A single
    # page shape can be reused by an album visit or download immediately after.
    return get(f"album/{_id(album_id)}/tracks", {"limit": 100, "index": index}, timeout=timeout)


def artist_releases(artist_id: str, *, timeout: float = DEFAULT_TIMEOUT_SEC) -> dict[str, Any]:
    return get(f"artist/{_id(artist_id)}/albums", {"limit": 100}, timeout=timeout)


def artist_top(artist_id: str, limit: int = 50, *, timeout: float = DEFAULT_TIMEOUT_SEC) -> list[dict[str, Any]]:
    coverage = 50 if limit <= 50 else 100
    return rows(f"artist/{_id(artist_id)}/top", {"limit": coverage}, timeout=timeout)[:limit]


def related_artists(artist_id: str, limit: int = RELATED_ARTIST_LIMIT, *, timeout: float = DEFAULT_TIMEOUT_SEC) -> list[dict[str, Any]]:
    coverage = RELATED_ARTIST_LIMIT if limit <= RELATED_ARTIST_LIMIT else MAX_RELATED_ARTIST_LIMIT
    return rows(f"artist/{_id(artist_id)}/related", {"limit": coverage}, timeout=timeout)[:limit]


def chart(kind: str, limit: int, *, timeout: float = DEFAULT_TIMEOUT_SEC) -> list[dict[str, Any]]:
    return rows(f"chart/0/{kind}", {"limit": limit}, timeout=timeout)


def proxy(path: str, params: Any) -> requests.Response:
    """Compatibility endpoint that preserves upstream bytes and status."""
    return session().get(f"{HOST}/{path}", params=params, timeout=20)


def clear_cache() -> None:
    """Drop every cached response. Tests and manual refreshes."""
    _memo.clear()


#: Deezer builds every picture URL from a hash and leaves the hash empty when it
#: has none (`/images/artist//1000x1000-….jpg`). That URL still answers 200 with
#: Deezer's own grey silhouette, so it looks like a picture to everything
#: downstream and replaces the gradient we draw for a missing one.
_PLACEHOLDER = re.compile(r"/images/[a-z]+//")


def is_placeholder_image(url: object) -> bool:
    """True for Deezer's stand-in picture: a URL with an empty image hash."""
    return isinstance(url, str) and bool(_PLACEHOLDER.search(url))


def image(row: dict[str, Any], field: str) -> str:
    """The largest real picture of `row` (`field` is `picture` or `cover`), or "".

    The bare `field` is only a fallback for rows that carry no sized URL: when
    they do, it names the same picture, so it is just as empty.
    """
    sized = [row.get(f"{field}_{size}") for size in ("xl", "big", "medium")]
    for url in sized if any(sized) else [row.get(field)]:
        if isinstance(url, str) and url and not is_placeholder_image(url):
            return url
    return ""
