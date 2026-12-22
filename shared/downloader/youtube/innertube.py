"""YouTube's own JSON API, asked directly for the two answers playback waits on.

yt-dlp reaches the same endpoints, but builds a new client for every call: a
new TLS connection, the 1.4 MB watch page, three player requests one after the
other and an HLS manifest nobody reads. Measured on the reference station a
stream took 1.36 s that way and 0.08 s here, over a pooled connection
(docs/internal/performance/fast-resolution.md).

What this module knows is deliberately little. The client descriptions come
from yt-dlp, so upgrading it upgrades them. Anything unexpected raises
`InnertubeError`, and every caller then falls back to yt-dlp, which stays the
authority on what YouTube currently accepts.
"""

from __future__ import annotations

import logging
import re
import threading
from functools import wraps
from http.cookiejar import DefaultCookiePolicy
from typing import Any, Iterator, Optional

import requests

from .ytdlp import force_ipv4, yt_proxy

logger = logging.getLogger(__name__)

# The one client whose audio formats need neither a PO token nor a JavaScript
# player: every production resolution on 2026-12-21 ended on it.
PLAYER_CLIENT = "visionos"
_TIMEOUT = (3, 6)
#: `type:video`, the filter behind yt-dlp's `ytsearch`.
_SEARCH_VIDEOS = "EgIQAfABAQ=="
#: YouTube Music's Songs tab.
_SEARCH_SONGS = "EgWKAQIIAWoKEAkQBRAKEAMQBA=="

_session_lock = threading.Lock()
_session: Optional[requests.Session] = None


class InnertubeError(Exception):
    """The direct call gave no usable answer; ask yt-dlp instead."""


class VisitorRejected(InnertubeError):
    """YouTube asked this visitor to prove it is not a bot."""


def _expecting(parse):
    """Make an answer of a shape nobody expected an `InnertubeError` like any
    other, so that yt-dlp is asked instead."""
    @wraps(parse)
    def read(*args: Any, **kwargs: Any) -> Any:
        try:
            return parse(*args, **kwargs)
        except (AttributeError, LookupError, TypeError, ValueError) as exc:
            raise InnertubeError(f"YouTube answered an unexpected document ({type(exc).__name__})") from exc
    return read


class _Adapter(requests.adapters.HTTPAdapter):
    """Pooled connections, over IPv4 when the station is told to.

    A stream URL is signed for the address that asked for it, so the address
    family has to be the one the audio is fetched over. Connections through a
    relay are untouched: they do not use this pool manager.
    """

    def init_poolmanager(self, *args: Any, **kwargs: Any) -> None:
        if force_ipv4():
            kwargs["source_address"] = ("0.0.0.0", 0)
        super().init_poolmanager(*args, **kwargs)


def new_session(pool_maxsize: int = 16) -> requests.Session:
    """A pooled session that never keeps a cookie.

    The visitor is stated in every request. A cookie jar would add a second,
    silent identity that outlives the one the caller chose.
    """
    session = requests.Session()
    session.cookies.set_policy(DefaultCookiePolicy(allowed_domains=[]))
    adapter = _Adapter(pool_connections=8, pool_maxsize=pool_maxsize, max_retries=0)
    session.mount("https://", adapter)
    session.mount("http://", adapter)
    return session


def session() -> requests.Session:
    global _session
    if _session is None:
        with _session_lock:
            if _session is None:
                _session = new_session()
    return _session


def proxies() -> Optional[dict[str, str]]:
    proxy = yt_proxy()
    return {"http": proxy, "https": proxy} if proxy else None


def _client(name: str) -> dict[str, Any]:
    from yt_dlp.extractor.youtube._base import INNERTUBE_CLIENTS

    try:
        return dict(INNERTUBE_CLIENTS[name]["INNERTUBE_CONTEXT"]["client"])
    except (KeyError, TypeError) as exc:
        raise InnertubeError(f"yt-dlp no longer describes the {name} client") from exc


def _post(url: str, client: dict[str, Any], body: dict[str, Any], headers: dict[str, str]) -> dict[str, Any]:
    from shared.process_runner import check_cancelled

    check_cancelled()
    payload = {"context": {"client": client}, **body}
    for attempt in range(2):
        try:
            response = session().post(url, json=payload, headers=headers, timeout=_TIMEOUT, proxies=proxies())
            break
        except requests.ConnectionError as exc:
            # A pooled connection the server closed while it sat idle. The
            # request is a read, so asking once more is safe.
            if attempt or isinstance(exc, requests.ConnectTimeout):
                raise InnertubeError(f"YouTube is unreachable: {type(exc).__name__}") from exc
        except requests.RequestException as exc:
            raise InnertubeError(f"YouTube is unreachable: {type(exc).__name__}") from exc
    if response.status_code != 200:
        raise InnertubeError(f"YouTube answered HTTP {response.status_code}")
    try:
        result = response.json()
    except ValueError as exc:
        raise InnertubeError("YouTube answered something other than JSON") from exc
    if not isinstance(result, dict):
        raise InnertubeError("YouTube answered an unexpected document")
    return result


# ── Player ───────────────────────────────────────────────────────────────────


@_expecting
def player(video_id: str, visitor: str) -> dict[str, Any]:
    """The player response for one video, or an error the caller can act on."""
    client = {**_client(PLAYER_CLIENT), "visitorData": visitor}
    headers = {"X-Goog-Visitor-Id": visitor}
    if client.get("userAgent"):
        headers["User-Agent"] = client["userAgent"]
    result = _post(
        "https://www.youtube.com/youtubei/v1/player?prettyPrint=false", client,
        {"videoId": video_id, "contentCheckOk": True, "racyCheckOk": True}, headers,
    )
    status = result.get("playabilityStatus")
    status = status if isinstance(status, dict) else {}
    if status.get("status") == "LOGIN_REQUIRED" and "bot" in str(status.get("reason") or "").lower():
        raise VisitorRejected("YouTube asked this visitor to sign in")
    if status.get("status") != "OK":
        # Age limits, regional blocks and removed videos: yt-dlp may still hold
        # a cookie or another client that helps, and words the reason better.
        raise InnertubeError(f"not playable: {status.get('status') or 'unknown'}")
    if (result.get("videoDetails") or {}).get("videoId") != video_id:
        raise InnertubeError("YouTube answered for another video")
    return result


_XTAGS = re.compile(r"[?&]xtags=([^&]+)")


def _track_rank(fmt: dict[str, Any]) -> int:
    """How surely a format is the upload's own audio, unprocessed.

    An upload may carry dubs and a copy with its loudness range compressed, all
    under the same itag. The format's URL names them in `xtags`.
    """
    from urllib.parse import unquote

    match = _XTAGS.search(str(fmt.get("url") or ""))
    tags = dict(
        tag.split("=", 1) for tag in unquote(match.group(1)).split(":") if "=" in tag
    ) if match else {}
    if fmt.get("isDrc") or tags.get("drc") == "1":
        return -2
    content = tags.get("acont")
    if content:
        return 2 if content == "original" else -1
    track = fmt.get("audioTrack")
    if isinstance(track, dict):
        return 1 if track.get("audioIsDefault") else 0
    return 1


@_expecting
def pick_audio(result: dict[str, Any]) -> dict[str, Any]:
    """The audio-only format playback wants, by the same order as
    `YDL_FORMAT_AUDIO_PREVIEW`: AAC up to 130 kbps, Opus up to 170 kbps, then
    the smallest of each."""
    streaming = result.get("streamingData")
    formats = streaming.get("adaptiveFormats") if isinstance(streaming, dict) else None
    usable = []
    for fmt in formats or []:
        mime = str(fmt.get("mimeType") or "")
        if not mime.startswith(("audio/mp4", "audio/webm")) or not fmt.get("url"):
            continue
        if not str(fmt.get("contentLength") or "").isdigit():
            continue  # a live stream: it has no end to download
        rate = float(fmt.get("averageBitrate") or fmt.get("bitrate") or 0) / 1000
        if rate > 0:
            usable.append((_track_rank(fmt), "mp4" if mime.startswith("audio/mp4") else "webm", rate, fmt))
    if not usable:
        raise InnertubeError("no audio-only format")
    best = max(rank for rank, *_ in usable)
    usable = [row for row in usable if row[0] == best]
    for container, ceiling in (("mp4", 130), ("webm", 170)):
        within = [row for row in usable if row[1] == container and row[2] <= ceiling]
        if within:
            return max(within, key=lambda row: row[2])[3]
    for container in ("mp4", "webm"):
        within = [row for row in usable if row[1] == container]
        if within:
            return min(within, key=lambda row: row[2])[3]
    raise InnertubeError("no audio-only format")


# ── Search ───────────────────────────────────────────────────────────────────


def _walk(node: Any, key: str) -> Iterator[dict[str, Any]]:
    """Every renderer called `key`, in page order. YouTube moves the containers
    around them between experiments; the renderers themselves are stable."""
    stack = [node]
    while stack:
        current = stack.pop()
        if isinstance(current, dict):
            found = current.get(key)
            if isinstance(found, dict):
                yield found
            stack.extend(reversed(current.values()))
        elif isinstance(current, list):
            stack.extend(reversed(current))


def _text(node: Any) -> str:
    if not isinstance(node, dict):
        return ""
    if isinstance(node.get("simpleText"), str):
        return node["simpleText"].strip()
    runs = node.get("runs")
    return "".join(str(run.get("text") or "") for run in runs if isinstance(run, dict)).strip() if isinstance(runs, list) else ""


def _seconds(text: str) -> int:
    parts = text.strip().split(":")
    if not 2 <= len(parts) <= 3 or not all(part.isdigit() for part in parts):
        return 0
    total = 0
    for part in parts:
        total = total * 60 + int(part)
    return total


def _count(text: str) -> int:
    digits = re.sub(r"[^0-9]", "", text)
    return int(digits) if digits else 0


@_expecting
def search_videos(query: str) -> list[dict[str, Any]]:
    """One page (about 20) of YouTube videos, shaped like yt-dlp flat entries."""
    result = _post(
        "https://www.youtube.com/youtubei/v1/search?prettyPrint=false", {**_client("web"), "hl": "en"},
        {"query": query, "params": _SEARCH_VIDEOS}, {"Origin": "https://www.youtube.com"},
    )
    if "contents" not in result:
        raise InnertubeError("YouTube answered a search without results")
    entries = []
    for row in _walk(result["contents"], "videoRenderer"):
        video_id, title = row.get("videoId"), _text(row.get("title"))
        if not video_id or not title:
            continue
        channel = _text(row.get("longBylineText")) or _text(row.get("ownerText"))
        entries.append({
            "id": video_id,
            "title": title,
            "channel": channel,
            "uploader": channel,
            # Absent on a live broadcast, which yt-dlp reports the same way.
            "duration": _seconds(_text(row.get("lengthText"))) or None,
            "view_count": _count(_text(row.get("viewCountText"))),
            "thumbnails": (row.get("thumbnail") or {}).get("thumbnails") or [],
        })
    return entries


_BROWSE_TYPE = "browseEndpointContextMusicConfig"


def _page_type(run: dict[str, Any]) -> str:
    endpoint = (run.get("navigationEndpoint") or {}).get("browseEndpoint") or {}
    config = (endpoint.get("browseEndpointContextSupportedConfigs") or {}).get(_BROWSE_TYPE) or {}
    return str(config.get("pageType") or "")


@_expecting
def search_songs(query: str) -> list[dict[str, Any]]:
    """YouTube Music's Songs tab, with the performer, album and length that the
    page yt-dlp reads leaves out."""
    result = _post(
        "https://music.youtube.com/youtubei/v1/search?prettyPrint=false", {**_client("web_music"), "hl": "en"},
        {"query": query, "params": _SEARCH_SONGS}, {"Origin": "https://music.youtube.com"},
    )
    if "contents" not in result:
        raise InnertubeError("YouTube Music answered a search without results")
    entries = []
    for row in _walk(result["contents"], "musicResponsiveListItemRenderer"):
        columns = [
            (column.get("musicResponsiveListItemFlexColumnRenderer") or {}).get("text") or {}
            for column in row.get("flexColumns") or [] if isinstance(column, dict)
        ]
        if not columns:
            continue
        title = _text(columns[0])
        watch = next(_walk(columns[0], "watchEndpoint"), None) or next(_walk(row, "watchEndpoint"), None) or {}
        video_id = watch.get("videoId") or (row.get("playlistItemData") or {}).get("videoId")
        if not video_id or not title:
            continue
        artists, album, duration = [], "", 0
        for column in columns[1:]:
            for run in column.get("runs") or []:
                text = str(run.get("text") or "").strip()
                kind = _page_type(run)
                if kind == "MUSIC_PAGE_TYPE_ARTIST" and text:
                    artists.append(text)
                elif kind == "MUSIC_PAGE_TYPE_ALBUM" and text:
                    album = text
                elif not duration:
                    duration = _seconds(text)
        thumbnails = next(_walk(row, "musicThumbnailRenderer"), {}).get("thumbnail") or {}
        entries.append({
            "id": video_id,
            "title": title,
            "artists": artists,
            "channel": ", ".join(artists),
            "album": album or None,
            "duration": duration or None,
            "thumbnails": thumbnails.get("thumbnails") or [],
        })
    return entries
