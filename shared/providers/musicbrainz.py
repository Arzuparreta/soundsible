"""Public MusicBrainz requests shared by catalog search and discovery federation."""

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
        if path == "url" and response.status_code == 404:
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


def clear_cache() -> None:
    _memo.clear()
