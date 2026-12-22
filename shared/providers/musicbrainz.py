"""Public MusicBrainz requests shared by catalog search, discovery, and Classic.

Every request of the station goes through one pooled connection and one
courtesy limit of a request per second. The recording search behind the search
bar also stops asking for a while when MusicBrainz is not answering
(`SearchPaused`): its rows only corroborate what the other providers say, and
each request it wastes is a second taken from discovery and Classic, which ask
for things nobody else knows and so always try.
"""

from __future__ import annotations

import logging
from threading import Lock
from time import monotonic, sleep
from typing import Any, Optional

import requests
from requests.adapters import HTTPAdapter

from shared.memo import Memo
from shared.version import resolve_version

logger = logging.getLogger(__name__)

_URL = "https://musicbrainz.org/ws/2"
_memo: Memo[dict[str, Any]] = Memo(ttl_sec=600, maxsize=256)
_lock = Lock()
_next_request = 0.0
_session: Optional[requests.Session] = None
_session_lock = Lock()

#: Recording searches that must fail in a row before they stop, and for how long
#: (measured on 2026-12-22: six of six failed, over at least several minutes).
_SEARCH_FAILURES = 3
_SEARCH_PAUSE_SEC = 300.0


class SearchPaused(RuntimeError):
    """MusicBrainz failed several searches in a row and is being left alone."""


class _Breaker:
    """Stops a request that keeps failing, and lets one through now and then."""

    def __init__(self, failures: int, pause_sec: float) -> None:
        self._limit, self._pause = failures, pause_sec
        self._lock = Lock()
        self._failures = 0
        self._retry_at = 0.0

    def check(self) -> None:
        with self._lock:
            if self._failures < self._limit:
                return
            now = monotonic()
            if now < self._retry_at:
                raise SearchPaused("MusicBrainz is not answering; searches continue without it")

    def asking(self) -> None:
        """A request goes out now. After a pause it is the probe, and the rest
        are refused until it reports back."""
        self.check()
        with self._lock:
            if self._failures >= self._limit:
                self._retry_at = monotonic() + self._pause

    def failed(self) -> None:
        with self._lock:
            self._failures += 1
            self._retry_at = monotonic() + self._pause
            if self._failures == self._limit:
                logger.warning("MusicBrainz failed %d searches in a row; pausing them for %.0f s",
                               self._failures, self._pause)

    def answered(self) -> None:
        with self._lock:
            self._failures = 0


_search_breaker = _Breaker(_SEARCH_FAILURES, _SEARCH_PAUSE_SEC)


def session() -> requests.Session:
    """The shared session every MusicBrainz call goes through."""
    global _session
    if _session is None:
        with _session_lock:
            if _session is None:
                built = requests.Session()
                built.mount("https://", HTTPAdapter(pool_connections=1, pool_maxsize=4))
                built.headers["User-Agent"] = (
                    f"Soundsible/{resolve_version()} (https://github.com/Arzuparreta/soundsible)"
                )
                _session = built
    return _session


def _refused(response: Any) -> bool:
    """Whether an error status is about the service rather than this one query."""
    status = getattr(response, "status_code", 200)
    return status == 429 or status >= 500


def _get(
    path: str, params: dict[str, str | int], timeout: float, *, breaker: Optional[_Breaker] = None,
) -> dict[str, Any]:
    key = f"{path}:{sorted(params.items())}"

    def fetch() -> dict[str, Any]:
        global _next_request
        if breaker:
            breaker.check()
        deadline = monotonic() + timeout
        # Waiting in line here says nothing about MusicBrainz, so running out of
        # time before asking is not a failure of the service.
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
        left = deadline - monotonic()
        if breaker:
            breaker.asking()
        try:
            response = session().get(f"{_URL}/{path}", params=params, timeout=max(0.01, left))
        except requests.RequestException as exc:
            # Most of the time may have gone by in the line above, and then a
            # timeout says as little about MusicBrainz as the line does.
            if breaker and not (isinstance(exc, requests.Timeout) and left < timeout / 2):
                breaker.failed()
            raise
        if breaker:
            breaker.failed() if _refused(response) else breaker.answered()
        if (
            path == "url" or path.startswith(("isrc/", "work/", "artist/"))
        ) and getattr(response, "status_code", None) == 404:
            return {}
        response.raise_for_status()
        payload = response.json()
        return payload if isinstance(payload, dict) else {}

    return _memo.resolve(key, fetch, wait_timeout_sec=timeout)


def search_recordings(query: str, limit: int, *, timeout: float = 6) -> list[dict[str, Any]]:
    """Recordings matching free text. Raises `SearchPaused` while MusicBrainz is not answering."""
    rows = _get(
        "recording/", {"query": query, "limit": limit, "fmt": "json"}, timeout, breaker=_search_breaker,
    ).get("recordings")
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
