"""Public Open Opus client (CC0 curation layer for classical works and performer roles)."""

from __future__ import annotations

import logging
import threading
from typing import Any, Optional

import requests
from requests.adapters import HTTPAdapter

from shared.memo import Memo

logger = logging.getLogger(__name__)

HOST = "https://api.openopus.org"
USER_AGENT = "Soundsible/1.0"
DEFAULT_TIMEOUT_SEC = 10.0
DUMP_TIMEOUT_SEC = 30.0

_session_lock = threading.Lock()
_session: Optional[requests.Session] = None
_memo: Memo[dict[str, Any]] = Memo(ttl_sec=1800, maxsize=256)


def session() -> requests.Session:
    global _session
    if _session is not None:
        return _session
    with _session_lock:
        if _session is None:
            built = requests.Session()
            adapter = HTTPAdapter(pool_connections=2, pool_maxsize=8)
            built.mount("https://", adapter)
            built.headers["User-Agent"] = USER_AGENT
            _session = built
    return _session


def _get(path: str, *, timeout: float = DEFAULT_TIMEOUT_SEC) -> dict[str, Any]:
    def fetch() -> dict[str, Any]:
        resp = session().get(f"{HOST}/{path.lstrip('/')}", timeout=timeout)
        resp.raise_for_status()
        payload = resp.json()
        return payload if isinstance(payload, dict) else {}

    return _memo.resolve(f"GET:{path}", fetch, wait_timeout_sec=timeout)


def list_popular_composers(*, timeout: float = DEFAULT_TIMEOUT_SEC) -> list[dict[str, Any]]:
    rows = _get("composer/list/pop.json", timeout=timeout).get("composers")
    return rows if isinstance(rows, list) else []


def list_recommended_composers(*, timeout: float = DEFAULT_TIMEOUT_SEC) -> list[dict[str, Any]]:
    rows = _get("composer/list/rec.json", timeout=timeout).get("composers")
    return rows if isinstance(rows, list) else []


def list_composers_by_epoch(epoch: str, *, timeout: float = DEFAULT_TIMEOUT_SEC) -> list[dict[str, Any]]:
    clean = str(epoch or "").strip()
    if not clean:
        return []
    rows = _get(f"composer/list/epoch/{clean}.json", timeout=timeout).get("composers")
    return rows if isinstance(rows, list) else []


def search_composers(query: str, *, timeout: float = DEFAULT_TIMEOUT_SEC) -> list[dict[str, Any]]:
    clean = str(query or "").strip()
    if not clean:
        return []
    rows = _get(f"composer/list/search/{clean}.json", timeout=timeout).get("composers")
    return rows if isinstance(rows, list) else []


def get_composer_works(
    composer_id: str | int,
    genre: str = "all",
    *,
    timeout: float = DEFAULT_TIMEOUT_SEC,
) -> dict[str, Any]:
    cid = str(composer_id or "").strip()
    if not cid:
        return {}
    clean_genre = str(genre or "all").strip() or "all"
    return _get(f"work/list/composer/{cid}/genre/{clean_genre}.json", timeout=timeout)


def fetch_dump(*, timeout: float = DUMP_TIMEOUT_SEC) -> dict[str, Any]:
    """Fetch the full Open Opus CC0 catalogue dump (`/work/dump.json`)."""
    return _get("work/dump.json", timeout=timeout)


def lookup_performer_roles(
    names: list[str],
    *,
    timeout: float = DEFAULT_TIMEOUT_SEC,
) -> dict[str, str]:
    """Look up performer roles using `POST /dyn/performer/list` (best-effort)."""
    cleaned = [str(name).strip() for name in names if str(name).strip()]
    if not cleaned:
        return {}
    cache_key = f"POST:performer:{sorted(set(cleaned))}"

    def fetch() -> dict[str, Any]:
        resp = session().post(
            f"{HOST}/dyn/performer/list",
            data={"names": json_dumps_names(cleaned)},
            timeout=timeout,
        )
        resp.raise_for_status()
        payload = resp.json()
        return payload if isinstance(payload, dict) else {}

    try:
        payload = _memo.resolve(cache_key, fetch, wait_timeout_sec=timeout)
    except Exception as exc:
        logger.debug("Open Opus performer role lookup failed: %s", exc)
        return {}
    raw = payload.get("performers") if isinstance(payload.get("performers"), dict) else {}
    out: dict[str, str] = {}
    for name, info in raw.items():
        if isinstance(info, dict) and info.get("role"):
            out[str(name)] = str(info["role"])
        elif isinstance(info, str) and info:
            out[str(name)] = info
    return out


def json_dumps_names(names: list[str]) -> str:
    import json

    return json.dumps(names)


def clear_cache() -> None:
    _memo.clear()
