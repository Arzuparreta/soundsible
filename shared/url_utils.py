"""
URL helpers for Soundsible: YouTube links, and the check every outbound fetch
of a user-supplied URL goes through.
"""

import ipaddress
from typing import Any, Callable, Optional
from urllib.parse import urlparse, parse_qs, urlencode, urljoin, urlunparse


_REDIRECT_STATUSES = frozenset({301, 302, 303, 307, 308})


def normalize_youtube_url(url: str) -> str:
    """
    Normalize YouTube/YouTube Music URL to a single-video URL (no list=, index=, etc.).
    Address-bar links often include list= and cause wrong/failed downloads; Share → Copy link is correct.
    """
    if not url or not isinstance(url, str):
        return url
    url = url.strip()
    if "youtube.com" not in url and "youtu.be" not in url:
        return url
    try:
        parsed = urlparse(url)
        if "youtu.be" in parsed.netloc:
            video_id = (parsed.path or "").strip("/").split("?")[0].split("/")[0]
            if video_id:
                return f"https://www.youtube.com/watch?v={video_id}"
            return url
        q = parse_qs(parsed.query)
        video_id = (q.get("v") or [None])[0]
        if not video_id:
            return url
        # Note: Keep only V= and optionally si=; drop list, index, and all other params
        new_query = {"v": video_id}
        if "si" in q and q["si"]:
            new_query["si"] = q["si"][0]
        return urlunparse((parsed.scheme or "https", parsed.netloc or "www.youtube.com", parsed.path, "", urlencode(new_query), ""))
    except Exception:
        return url


def extract_youtube_video_id(url: str) -> Optional[str]:
    """Extract YouTube video id from youtube.com/youtu.be/music.youtube.com URLs."""
    if not url:
        return None
    try:
        parsed = urlparse(url.strip())
        host = (parsed.netloc or "").lower()
        if "youtu.be" in host:
            vid = (parsed.path or "").strip("/").split("/")[0]
            return vid or None
        if "youtube.com" in host:
            q = parse_qs(parsed.query)
            vid = (q.get("v") or [None])[0]
            return vid or None
    except Exception:
        return None
    return None


def validate_youtube_video_id(video_id: str) -> bool:
    """Allow only safe YouTube video id (11 chars, alphanumeric + -_)."""
    if not video_id or len(video_id) != 11:
        return False
    return all(c.isalnum() or c in '-_' for c in video_id)


def assert_safe_http_url(url: str) -> None:
    """Reject obvious SSRF targets for RSS/enclosure fetches."""
    if not url or not isinstance(url, str):
        raise ValueError("Invalid URL")
    u = url.strip()
    parsed = urlparse(u)
    if parsed.scheme not in ("http", "https"):
        raise ValueError("Only http(s) URLs are allowed")
    host = (parsed.hostname or "").lower()
    if not host:
        raise ValueError("Missing host")
    if host in ("localhost", "127.0.0.1", "::1", "0.0.0.0"):
        raise ValueError("Host not allowed")
    try:
        ip = ipaddress.ip_address(host)
    except ValueError:
        return
    if ip.is_private or ip.is_loopback or ip.is_link_local or ip.is_reserved:
        raise ValueError("Host not allowed")


class TooManyRedirectsError(Exception):
    """Raised when an outbound HTTP request exceeds its redirect limit."""


def safe_http_get(
    url: str,
    *,
    headers: Optional[dict[str, str]] = None,
    timeout: Any = (10, 30),
    stream: bool = True,
    max_redirects: int = 20,
    getter: Optional[Callable[..., Any]] = None,
):
    """Fetch a URL while validating every redirect hop against SSRF rules."""
    if getter is None:
        import requests

        getter = requests.get

    current = url
    for _ in range(max_redirects + 1):
        assert_safe_http_url(current)
        resp = getter(
            current,
            headers=headers,
            timeout=timeout,
            stream=stream,
            allow_redirects=False,
        )
        location = (getattr(resp, "headers", None) or {}).get("Location") or (
            getattr(resp, "headers", None) or {}
        ).get("location")
        if getattr(resp, "status_code", None) in _REDIRECT_STATUSES and location:
            resp.close()
            current = urljoin(current, location.strip())
            continue
        return resp
    raise TooManyRedirectsError("Too many redirects")
