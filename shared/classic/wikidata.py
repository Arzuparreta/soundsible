"""Optional Wikidata SPARQL enrichment (portraits and localized composer descriptions)."""

from __future__ import annotations

import logging
import re
from typing import Any

import requests

from shared.memo import Memo
from shared.version import resolve_version

logger = logging.getLogger(__name__)

SPARQL_ENDPOINT = "https://query.wikidata.org/sparql"
_MBID_RE = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", re.I)
_memo: Memo[dict[str, str]] = Memo(ttl_sec=3600, maxsize=256)


def lookup_composer_portrait_and_description(
    mbid: str,
    *,
    lang: str = "en",
    timeout: float = 4.0,
) -> dict[str, str]:
    """Return optional `{portrait_url, description}` for a MusicBrainz artist ID."""
    clean_mbid = str(mbid or "").strip().lower()
    if not _MBID_RE.fullmatch(clean_mbid):
        return {}
    clean_lang = re.sub(r"[^a-zA-Z-]", "", lang or "en")[:8] or "en"
    key = f"{clean_mbid}:{clean_lang}"

    def fetch() -> dict[str, str]:
        query = (
            "SELECT ?image ?desc WHERE { "
            f'?item wdt:P434 "{clean_mbid}" . '
            "OPTIONAL { ?item wdt:P18 ?image . } "
            "OPTIONAL { "
            "  ?item schema:description ?desc . "
            f'  FILTER(LANG(?desc) = "{clean_lang}" || LANG(?desc) = "en") '
            "} "
            "} LIMIT 2"
        )
        try:
            resp = requests.get(
                SPARQL_ENDPOINT,
                params={"query": query, "format": "json"},
                headers={
                    "Accept": "application/sparql-results+json",
                    "User-Agent": f"Soundsible/{resolve_version()} (https://github.com/Arzuparreta/soundsible)",
                },
                timeout=timeout,
            )
            resp.raise_for_status()
            data: dict[str, Any] = resp.json()
        except Exception as exc:
            logger.debug("Wikidata lookup failed for %s: %s", clean_mbid, exc)
            return {}
        bindings = ((data.get("results") or {}).get("bindings") or [])
        if not isinstance(bindings, list) or not bindings:
            return {}
        row = bindings[0] if isinstance(bindings[0], dict) else {}
        out: dict[str, str] = {}
        image_val = (row.get("image") or {}).get("value")
        if isinstance(image_val, str) and image_val.startswith("http"):
            # Wikimedia Commons Special:FilePath supports width parameter for lightweight thumbnails.
            out["portrait_url"] = image_val.replace("http://", "https://", 1)
        desc_val = (row.get("desc") or {}).get("value")
        if isinstance(desc_val, str) and desc_val.strip():
            out["description"] = desc_val.strip()
        return out

    return _memo.resolve(key, fetch, wait_timeout_sec=timeout)


def clear_cache() -> None:
    _memo.clear()
