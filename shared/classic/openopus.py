"""Open Opus performer roles (CC0).

The composer and work catalogue comes from the snapshot that
`scripts/build_classic_catalogue.py` builds, not from live requests.
"""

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
