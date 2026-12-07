"""Public MusicBrainz requests shared by catalog search, discovery, and Classic."""

from threading import Lock
from time import monotonic, sleep
from typing import Any

import requests

from shared.memo import Memo
from shared.version import resolve_version

_URL = "https://musicbrainz.org/ws/2"
_memo: Memo[dict[str, Any]] = Memo(ttl_sec=600, maxsize=256)
_lock = Lock()
_next_request = 0.0


def _get(path: str, params: dict[str, str | int], timeout: float) -> dict[str, Any]:
    key = f"{path}:{sorted(params.items())}"

    def fetch() -> dict[str, Any]:
        global _next_request
        deadline = monotonic() + timeout
        if not _lock.acquire(timeout=timeout):
            raise TimeoutError("MusicBrainz request budget exhausted")
        try:
            delay = _next_request - monotonic()
            if delay >= deadline - monotonic():
                raise TimeoutError("MusicBrainz request budget exhausted")
            if delay > 0:
                sleep(delay)
            _next_request = monotonic() + 1
        finally:
            _lock.release()
        response = requests.get(
            f"{_URL}/{path}", params=params, timeout=max(0.01, deadline - monotonic()),
            headers={"User-Agent": f"Soundsible/{resolve_version()} (https://github.com/Arzuparreta/soundsible)"},
        )
        if (
            path == "url" or path.startswith(("isrc/", "work/", "artist/"))
        ) and getattr(response, "status_code", None) == 404:
            return {}
        response.raise_for_status()
        payload = response.json()
        return payload if isinstance(payload, dict) else {}

    return _memo.resolve(key, fetch, wait_timeout_sec=timeout)


def search_recordings(query: str, limit: int, *, timeout: float = 6) -> list[dict[str, Any]]:
    rows = _get("recording/", {"query": query, "limit": limit, "fmt": "json"}, timeout).get("recordings")
    return rows if isinstance(rows, list) else []


def deezer_artist_relations(deezer_id: str, *, timeout: float) -> list[dict[str, Any]]:
    rows = _get("url", {
        "resource": f"https://www.deezer.com/artist/{deezer_id}",
        "inc": "artist-rels", "fmt": "json",
    }, timeout).get("relations")
    return rows if isinstance(rows, list) else []


def search_works(query: str, limit: int = 25, *, timeout: float = 8) -> list[dict[str, Any]]:
    """Search MusicBrainz works using Lucene query syntax."""
    rows = _get("work/", {"query": query, "limit": min(max(limit, 1), 100), "fmt": "json"}, timeout).get("works")
    return rows if isinstance(rows, list) else []


def get_work(mbid: str, *, timeout: float = 8) -> dict[str, Any]:
    """Fetch a MusicBrainz work with part relations, artist relations, and localized aliases."""
    clean_id = str(mbid or "").strip()
    if not clean_id:
        return {}
    return _get(
        f"work/{clean_id}",
        {"inc": "work-rels+artist-rels+aliases", "fmt": "json"},
        timeout,
    )


def search_artists(query: str, limit: int = 15, *, timeout: float = 8) -> list[dict[str, Any]]:
    """Search MusicBrainz artists (composers, ensembles, performers)."""
    rows = _get("artist/", {"query": query, "limit": min(max(limit, 1), 50), "fmt": "json"}, timeout).get("artists")
    return rows if isinstance(rows, list) else []


def get_artist_works(
    artist_mbid: str,
    *,
    limit: int = 100,
    offset: int = 0,
    timeout: float = 8,
) -> dict[str, Any]:
    """Browse works connected to an artist MBID."""
    clean_id = str(artist_mbid or "").strip()
    if not clean_id:
        return {"works": [], "work-count": 0}
    return _get(
        "work",
        {
            "artist": clean_id,
            "limit": min(max(limit, 1), 100),
            "offset": max(offset, 0),
            "inc": "aliases+work-rels",
            "fmt": "json",
        },
        timeout,
    )


def lookup_isrc_works(isrc: str, *, timeout: float = 8) -> list[dict[str, Any]]:
    """Resolve an ISRC to MusicBrainz recordings and linked works."""
    clean_isrc = str(isrc or "").strip().upper()
    if not clean_isrc:
        return []
    rows = _get(
        f"isrc/{clean_isrc}",
        {"inc": "work-rels+artist-credits", "fmt": "json"},
        timeout,
    ).get("recordings")
    return rows if isinstance(rows, list) else []


def get_work_recordings(work_mbid: str, *, limit: int = 50, timeout: float = 8) -> list[dict[str, Any]]:
    """Fetch MusicBrainz recordings linked to a work MBID as cross-check evidence."""
    clean_id = str(work_mbid or "").strip()
    if not clean_id:
        return []
    rows = _get(
        "recording",
        {
            "work": clean_id,
            "limit": min(max(limit, 1), 100),
            "inc": "artist-credits+isrcs",
            "fmt": "json",
        },
        timeout,
    ).get("recordings")
    return rows if isinstance(rows, list) else []


def clear_cache() -> None:
    _memo.clear()
