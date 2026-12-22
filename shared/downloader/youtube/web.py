"""The small plain-HTTP calls to youtube.com that need no yt-dlp."""

from __future__ import annotations

import logging
import threading
from typing import Dict, Optional

import requests

from shared.memo import Memo

from .ids import is_valid_video_id, watch_url
from .ytdlp import search_cache_key, yt_proxy

logger = logging.getLogger(__name__)

_OEMBED_URL = "https://www.youtube.com/oembed"
_meta_session_lock = threading.Lock()
_meta_session: Optional[requests.Session] = None


def _youtube_meta_session() -> requests.Session:
    """Pooled session for the small YouTube metadata calls (oembed).

    These are a fan-out to one host, and on a relayed station every fresh
    connection is a ~330 ms handshake before the first byte. Pooling turns a
    row of them into one handshake plus cheap follow-ups.
    """
    global _meta_session
    if _meta_session is not None:
        return _meta_session
    with _meta_session_lock:
        if _meta_session is None:
            session = requests.Session()
            adapter = requests.adapters.HTTPAdapter(
                pool_connections=4, pool_maxsize=16, max_retries=0
            )
            session.mount("https://", adapter)
            session.mount("http://", adapter)
            _meta_session = session
    return _meta_session


def _youtube_proxies() -> Optional[Dict[str, str]]:
    """Relay settings for a plain YouTube request, when one is configured."""
    proxy = yt_proxy()
    return {"http": proxy, "https": proxy} if proxy else None


_creators: Memo[str] = Memo(ttl_sec=600, negative_ttl_sec=10, maxsize=512)


def oembed_creator(video_id: str) -> Optional[str]:
    if not is_valid_video_id(video_id):
        return None
    return _creators.resolve(search_cache_key(video_id, None, ("oembed",)), lambda: _oembed_creator(video_id) or "") or None


def _oembed_creator(video_id: str) -> Optional[str]:
    """The channel behind a video, from YouTube's public oembed endpoint.

    One small JSON response instead of a full extraction: eight of these run in
    ~120 ms against ~5.2 s for eight `extract_info` calls. It carries no
    duration, which is why anything that scores candidates asks a search that
    returns one rather than leaning on enrichment.
    """
    if not is_valid_video_id(video_id):
        return None
    try:
        response = _youtube_meta_session().get(
            _OEMBED_URL,
            params={"url": watch_url(video_id), "format": "json"},
            timeout=10,
            proxies=_youtube_proxies(),
        )
        if not response.ok:
            return None
        author = (response.json() or {}).get("author_name")
        return author.strip() if isinstance(author, str) and author.strip() else None
    except Exception as exc:
        logger.debug("[Search] oembed lookup failed for %s: %s", video_id, exc)
        return None
