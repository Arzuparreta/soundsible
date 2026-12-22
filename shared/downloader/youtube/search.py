"""Finding videos: text search, match candidates, related videos, peeks.

Every row comes back in one shape: id, title, duration, thumbnail,
webpage_url and channel, plus the song fields of `youtube_music_metadata`
(title and artist are the song, source_title the upload's own title).
"""

from __future__ import annotations

import logging
from concurrent.futures import ThreadPoolExecutor, as_completed
from typing import Any, Dict, List, Optional
from urllib.parse import quote
from itertools import islice

import yt_dlp

from shared.memo import Memo
from shared.music_identity import youtube_music_metadata
from shared.resolution_confidence import best_candidate
from shared.text_utils import identity_key
from shared.work import WorkCancelled, context_call
from shared.process_runner import check_cancelled as check

from ..config import prefer_ytmusic
from . import innertube
from .ids import is_valid_video_id, thumbnail_url, video_id_from_url, watch_url
from .artwork import thumbnail
from .web import oembed_creator
from .ytdlp import Cookies, apply_network_options

logger = logging.getLogger(__name__)


def _extract_options(**extra: Any) -> Dict[str, Any]:
    """Options for a metadata-only yt-dlp call, routed like every other call."""
    return apply_network_options({
        "quiet": True,
        "no_warnings": True,
        "extractor_args": {"youtube": {"player_client": ["android", "ios", "web"]}},
        **extra,
    })


def _entries(result: Any) -> List[Dict[str, Any]]:
    if not result or "entries" not in result or result["entries"] is None:
        return []
    raw = result["entries"]
    return raw if isinstance(raw, list) else list(raw)


def music_fields(entry: Dict[str, Any], channel: str) -> Dict[str, Any]:
    """The song an extracted entry is, keeping `channel` as provenance only.

    yt-dlp's `artist`/`artists` come from YouTube's own music metadata; say so,
    so the channel is only read for a performer when the entry has none.
    """
    return youtube_music_metadata({
        **entry,
        "channel": channel,
        "artist_metadata_explicit": bool(entry.get("artist") or entry.get("artists")),
    })


def peek_video_metadata(url: str, cookies: Cookies) -> Dict[str, Any]:
    """Single extract_info (no download) to recover title/artist when embedded tags are wrong.

    Try without cookies first: browser cookie jars can make yt-dlp fail format resolution for
    metadata-only extracts ("Requested format is not available") while public URLs work anonymously.
    Fall back to cookies.txt then browser cookies for age-restricted / signed-in cases.
    """
    base = _extract_options(skip_download=True)
    attempts: List[Dict[str, Any]] = [dict(base)]
    if cookies.usable_file():
        attempts.append({**base, "cookiefile": cookies.file})
    if cookies.browser:
        attempts.append({**base, "cookiesfrombrowser": (cookies.browser, None, None, None)})
    last_err: Optional[Exception] = None
    for opts in attempts:
        check()
        try:
            with yt_dlp.YoutubeDL(opts) as ydl:
                info = ydl.extract_info(url, download=False)
            if isinstance(info, dict) and info:
                return info
        except WorkCancelled:
            raise
        except Exception as e:
            last_err = e
            logger.debug("peek_video_metadata attempt failed for %s: %s", url, e)
    if last_err:
        logger.warning("peek_video_metadata failed for %s: %s", url, last_err)
    return {}


def peek_brief(url_or_id: str, cookies: Cookies) -> Optional[Dict[str, Any]]:
    """Lightweight YouTube metadata for UI (no download), in the search row shape."""
    raw = (url_or_id or "").strip()
    if not raw:
        return None
    if raw.startswith("http://") or raw.startswith("https://"):
        url = raw
    elif is_valid_video_id(raw):
        url = watch_url(raw)
    else:
        return None
    info = peek_video_metadata(url, cookies)
    if not info:
        return None
    vid_raw = info.get("id") or video_id_from_url(url)
    vid_s = str(vid_raw).strip() if vid_raw is not None else ""
    valid = is_valid_video_id(vid_s)
    title = (info.get("track") or info.get("title") or "").strip() or "Unknown"
    thumb = (thumbnail(info) or "").strip()
    if not thumb and valid:
        thumb = thumbnail_url(vid_s) or ""
    webpage = (info.get("webpage_url") or "").strip()
    if valid:
        webpage = watch_url(vid_s)
    elif not webpage:
        webpage = url
    channel = str(info.get("channel") or info.get("uploader") or "").strip()
    return {
        "id": vid_s if valid else vid_raw,
        "title": title,
        "duration": int(info.get("duration") or 0),
        "thumbnail": thumb,
        "webpage_url": webpage,
        "channel": channel,
        **music_fields(info, channel),
    }


def _search_row(entry: Dict[str, Any]) -> Optional[Dict[str, Any]]:
    if not entry:
        return None
    video_id = entry.get("id")
    if not video_id:
        return None
    title = (entry.get("title") or "").strip()
    if not title or title.lower() == "unknown":
        return None
    vid_s = str(video_id).strip()
    if is_valid_video_id(vid_s):
        webpage_url = watch_url(vid_s)
    else:
        raw = (entry.get("webpage_url") or entry.get("url") or "").strip()
        if raw.startswith("http://") or raw.startswith("https://"):
            webpage_url = raw
        elif raw.startswith("/"):
            webpage_url = f"https://www.youtube.com{raw}"
        elif raw:
            webpage_url = f"https://www.youtube.com/{raw.lstrip('/')}"
        else:
            webpage_url = watch_url(vid_s)
    raw_creator = entry.get("channel") or entry.get("uploader") or entry.get("artist")
    if raw_creator is None:
        creator = ""
    elif isinstance(raw_creator, str):
        creator = raw_creator.strip()
    elif isinstance(raw_creator, (list, tuple)):
        creator = ", ".join(str(x) for x in raw_creator if x).strip()
    else:
        creator = str(raw_creator).strip()
    return {
        "id": video_id,
        "title": title,
        "duration": entry.get("duration") or 0,
        "thumbnail": thumbnail(entry, thumbnail_url(video_id)),
        "webpage_url": webpage_url,
        **({"album": entry["album"]} if entry.get("album") else {}),
        "channel": creator,
        **music_fields(entry, creator),
    }


def _enrich_missing_creators(items: List[Dict[str, Any]]) -> None:
    """Fill in the channel for rows that came back without one.

    YouTube Music's page as yt-dlp reads it holds ids and titles and nothing
    else, so every row of that fallback needs this. It used to run a full extraction per row —
    8 rows measured 5.2 s, on top of a 0.9 s search — which is what made
    a cold resolve feel broken. The oembed endpoint answers the same
    question in a fraction of that: 8 rows in ~120 ms.

    Duration is deliberately not recovered here. oembed does not carry
    one, and the callers that actually need a duration score candidates
    against a known track — those ask `search_match_candidates`, whose
    search returns durations in the first place.
    """
    missing = [
        item
        for item in items
        if not (item.get("artist") or item.get("channel") or "").strip()
        and is_valid_video_id(str(item.get("id") or "").strip())
    ]
    if not missing:
        return
    with ThreadPoolExecutor(max_workers=min(8, len(missing))) as executor:
        futures = {
            executor.submit(context_call(oembed_creator, str(item.get("id") or ""))): item
            for item in missing
        }
        for future in as_completed(futures):
            item = futures[future]
            creator = future.result()
            if creator:
                item["artist"] = creator
                item["channel"] = creator
                item.update(youtube_music_metadata(item))


def enrich_creators(items: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Decorate a response without mutating its shared provider evidence."""
    rows = [dict(item) for item in items]
    _enrich_missing_creators(rows)
    return rows


#: The most rows one direct search can stand in for. It answers with a page of
#: about 20; a caller who asks for more than yt-dlp's usual 25 wants the depth.
_DIRECT_SEARCH_MAX = 25


def _direct_search(query: str, max_results: int, use_ytmusic: bool) -> List[Dict[str, Any]]:
    """One page of YouTube's own search, or nothing when yt-dlp has to answer.

    It is asked without the station's cookies even when some are configured. No
    result relies on them: they are there for videos that need a signed-in
    viewer to play, and metadata is already read anonymously first
    (`peek_video_metadata`). Search rows are also shared by every account, which
    an answer shaped by one person's YouTube history should not be. Where
    YouTube refuses the anonymous search, yt-dlp still asks with the cookies.
    """
    if max_results > _DIRECT_SEARCH_MAX:
        return []
    try:
        entries = innertube.search_songs(query) if use_ytmusic else innertube.search_videos(query)
    except innertube.InnertubeError as exc:
        logger.info("Direct YouTube search failed (use_ytmusic=%s), asking yt-dlp: %s", use_ytmusic, exc)
        return []
    if use_ytmusic:
        # A song's artwork comes as a 120-pixel thumbnail. The upload's own
        # image, which rows without thumbnails fall back to, is larger.
        entries = [{key: value for key, value in entry.items() if key != "thumbnails"} for entry in entries]
    rows = (_search_row(entry) for entry in entries)
    return [row for row in rows if row is not None][:max_results]


def _extracted_search(query: str, cookies: Cookies, max_results: int, use_ytmusic: bool) -> List[Dict[str, Any]]:
    """The same search through yt-dlp.

    YouTube Music is read from https://music.youtube.com/search?q=...#songs with
    extract_flat, whose rows carry no performer. A full per-video extract was
    very slow (~tens of seconds) and often set url= relative paths that broke
    clients expecting absolute watch URLs. No cookies on this path.

    Plain YouTube is ytsearchN:query with extract_flat (fast; uploader present).
    """
    if use_ytmusic:
        ydl_opts = _extract_options(extract_flat=True, playlistend=max_results, ignoreerrors=True)
        search_input = f"https://music.youtube.com/search?q={quote(query)}#songs"
    else:
        ydl_opts = _extract_options(extract_flat=True, **cookies.ydl_options())
        search_input = f"ytsearch{max_results}:{query}"
    with yt_dlp.YoutubeDL(ydl_opts) as ydl:
        entries = _entries(ydl.extract_info(search_input, download=False))
    rows = (_search_row(entry) for entry in (entries[:max_results] if use_ytmusic else entries))
    return [row for row in rows if row is not None]


def search_youtube(
    query: str,
    cookies: Cookies,
    max_results: int = 10,
    use_ytmusic: bool = True,
    enrich_missing: bool = True,
) -> List[Dict[str, Any]]:
    """Search YouTube (videos) or YouTube Music (songs) with plain text, unfiltered.

    YouTube's own API answers first: measured on 2026-12-22, 0.3-0.4 s and 2 ms
    of CPU against 1.0 s and 95 ms through yt-dlp, which stays as the fallback
    for an error or an empty answer. Rows have the same shape either way. A song
    states its performers itself, so they count as metadata, not as a channel's
    name; only yt-dlp's Music rows need `enrich_missing` to learn theirs.

    Errors propagate: the caller decides whether to try the other surface.
    """
    check()
    if not query or not query.strip():
        return []
    query = query.strip()
    try:
        out = _direct_search(query, max_results, use_ytmusic) or _extracted_search(
            query, cookies, max_results, use_ytmusic,
        )
        if use_ytmusic and enrich_missing:
            _enrich_missing_creators(out)
    except Exception as e:
        logger.warning("YouTube search error (use_ytmusic=%s): %s", use_ytmusic, e)
        raise
    return out


_search_results: Memo[list[dict[str, Any]]] = Memo(
    ttl_sec=180, negative_ttl_sec=20, maxsize=256,
)


def search_cached(
    query: str, cookies: Cookies, max_results: int, use_ytmusic: bool, enrich_missing: bool,
) -> list[dict[str, Any]]:
    """Reuse the public search cohort across Browse, Search and resolution."""
    from .ytdlp import search_cache_key

    if not query.strip():
        return []
    coverage = max(25, max_results) if not use_ytmusic else max_results
    key = search_cache_key(query, None if use_ytmusic else cookies, ("search", coverage, use_ytmusic))
    check()
    rows = _search_results.resolve(
        key, lambda: search_youtube(
            query, cookies, max_results=coverage, use_ytmusic=use_ytmusic, enrich_missing=False,
        ),
    )[:max_results]
    return enrich_creators(rows) if use_ytmusic and enrich_missing else [dict(row) for row in rows]


def search_match_candidates(
    artist: str, title: str, cookies: Cookies, max_results: int = 8
) -> List[Dict[str, Any]]:
    """Candidates to score against a track we already know.

    Deliberately the plain YouTube surface rather than the configured browse
    source. Scoring weighs title, channel and duration, and plain search always
    returns all three. YouTube Music's fallback through yt-dlp carries none of
    the last two, and recovering them costs a full extraction per candidate —
    5.2 s for eight. The ranking YouTube Music would add is
    redundant here anyway, because `best_candidate` re-ranks every result
    against the artist, title and duration we already hold.
    """
    query = f"{title} {artist}".strip()
    if not query:
        return []
    rows = search_cached(query, cookies, max_results, use_ytmusic=False, enrich_missing=False)
    if not rows and artist and title:
        # Some full song queries return an empty videos search even though the
        # official upload exists (e.g. Robe's "Por Ser un Pervertido"). Music
        # search is independent. Ask it only on this miss, then recover the
        # real lengths it left out for at most three plausible candidates.
        # Never invent a duration from the catalog to inflate confidence.
        music = search_cached(query, cookies, max_results, use_ytmusic=True, enrich_missing=True)
        _, _, _, ranked = best_candidate(artist, title, None, music, top_n=3)
        plausible = []
        for row in ranked:
            music = youtube_music_metadata(row)
            # A song credits each performer on its own; the request may name
            # only the first of them.
            credited = [music['artist'], *(music['artists'] or [])]
            if (row['confidence_reason'] == 'title_artist'
                    and identity_key(title, artist) in {identity_key(music['title'], name) for name in credited}):
                plausible.append(row)

        def recover(row):
            if row.get('duration'):
                return row
            try:
                return peek_brief(str(row['id']), cookies)
            except WorkCancelled:
                raise
            except Exception as exc:
                logger.debug('Fallback candidate metadata failed for %s: %s', row['id'], exc)
                return None
        if plausible:
            with ThreadPoolExecutor(max_workers=3) as executor:
                futures = [executor.submit(context_call(recover, row)) for row in plausible]
                rows = [row for future in futures if (row := future.result())]
    # Matching scores the upload itself — its official/lyrics/version
    # markers — so it gets the title as uploaded, not the song title.
    return [{**row, "title": row.get("source_title") or row.get("title")} for row in rows]


def _related_row(entry: Dict[str, Any]) -> Optional[Dict[str, Any]]:
    if not entry:
        return None
    video_id = entry.get("id")
    if not video_id:
        return None
    channel = entry.get("channel") or entry.get("uploader") or ""
    return {
        "id": video_id,
        "title": (entry.get("title") or "").strip() or "Unknown",
        "duration": entry.get("duration") or 0,
        "thumbnail": thumbnail(entry, thumbnail_url(video_id)),
        "webpage_url": entry.get("url") or entry.get("webpage_url") or watch_url(video_id),
        "channel": channel,
        **music_fields(entry, channel),
    }


def get_related_videos(
    seed_video_id: str,
    cookies: Cookies,
    max_results: int = 25,
    enrich: bool = True,
) -> List[Dict[str, Any]]:
    """Related videos for a seed, in the search row shape.

    Order of attempts:
      1. RD mix playlist (flat extraction) — one yt-dlp call, deterministic,
         matches YouTube's official "Radio" mix for the seed. No fan-out.
      2. A search by the seed's own title and artist. `enrich=False` skips
         the creator fan-out, which can add several seconds.
      3. RD mix without flat extraction (full per-entry extract) — last resort.
    """
    if not is_valid_video_id(seed_video_id):
        return []

    def _try_extract(ydl_opts: dict, url: str) -> List[Dict[str, Any]]:
        check()
        with yt_dlp.YoutubeDL(ydl_opts) as ydl:
            result = ydl.extract_info(url, download=False)
        if not result or "entries" not in result:
            logger.debug(
                "[Discover] get_related_videos: no entries in result (keys: %s)",
                list(result.keys()) if result else "None",
            )
            return []
        check()
        rows = (_related_row(entry) for entry in islice(result.get("entries") or [], max_results))
        return [row for row in rows if row is not None]

    base_opts = _extract_options(socket_timeout=12, playlistend=max_results,
                                 lazy_playlist=True, **cookies.ydl_options())
    mix_url = f"{watch_url(seed_video_id)}&list=RD{seed_video_id}&start_radio=1"

    try:
        results = _try_extract({**base_opts, "extract_flat": "in_playlist", "noplaylist": False}, mix_url)
        if results:
            return results
    except WorkCancelled:
        raise
    except Exception as e:
        logger.debug("[Discover] get_related_videos RD flat failed: %s", e)

    try:
        check()
        info = peek_video_metadata(watch_url(seed_video_id), cookies)
        if info:
            title = str(info.get("track") or info.get("title") or "").strip()
            raw_artist = info.get("artist") or info.get("channel") or info.get("uploader") or ""
            if isinstance(raw_artist, (list, tuple)):
                artist = ", ".join(str(x) for x in raw_artist if x)
            else:
                artist = str(raw_artist).strip() if isinstance(raw_artist, str) else ""
            query = f"{title} {artist}".strip()
            if query:
                results = search_cached(
                    query,
                    cookies,
                    max_results=max_results,
                    use_ytmusic=prefer_ytmusic(),
                    enrich_missing=enrich,
                )
                results = [r for r in results if str(r.get("id", "")) != seed_video_id]
                if results:
                    return results
    except WorkCancelled:
        raise
    except Exception as e:
        logger.debug("[Discover] get_related_videos search fallback failed: %s", e)

    try:
        results = _try_extract({**base_opts, "noplaylist": False}, mix_url)
        if results:
            return results
    except WorkCancelled:
        raise
    except Exception as e:
        logger.debug("[Discover] get_related_videos RD full failed: %s", e)

    return []


def search_ytmusic_albums(
    query: str,
    cookies: Optional[Cookies] = None,
    max_results: int = 8,
) -> List[Dict[str, Any]]:
    """Search YouTube Music's `#albums` surface returning browse/playlist candidates.

    Used by Soundsible Classic to resolve a whole release as one unit so every
    movement comes from the same performance.
    """
    check()
    clean = (query or "").strip()
    if not clean:
        return []
    ydl_opts = _extract_options(extract_flat=True, playlistend=max_results, ignoreerrors=True)
    search_url = f"https://music.youtube.com/search?q={quote(clean)}#albums"
    with yt_dlp.YoutubeDL(ydl_opts) as ydl:
        entries = _entries(ydl.extract_info(search_url, download=False))
    out: List[Dict[str, Any]] = []
    seen: set[str] = set()
    for entry in entries:
        if not isinstance(entry, dict):
            continue
        raw_id = str(entry.get("id") or entry.get("browse_id") or "").strip()
        raw_url = str(entry.get("url") or entry.get("webpage_url") or "").strip()
        if not raw_id and "MPREb_" in raw_url:
            raw_id = "MPREb_" + raw_url.split("MPREb_", 1)[1].split("/", 1)[0].split("?", 1)[0]
        if not raw_id and "list=OLAK5uy_" in raw_url:
            raw_id = "OLAK5uy_" + raw_url.split("list=OLAK5uy_", 1)[1].split("&", 1)[0]
        if not raw_id or raw_id in seen:
            continue
        seen.add(raw_id)
        if raw_url.startswith("/"):
            raw_url = f"https://music.youtube.com{raw_url}"
        elif not raw_url:
            raw_url = (
                f"https://music.youtube.com/playlist?list={raw_id}"
                if raw_id.startswith("OLAK5uy_")
                else f"https://music.youtube.com/browse/{raw_id}"
            )
        out.append({
            "id": raw_id,
            "browse_id": raw_id,
            "title": str(entry.get("title") or "").strip(),
            "url": raw_url,
            "thumbnail": thumbnail(entry, ""),
        })
        if len(out) >= max_results:
            break
    return out


def extract_ytmusic_album(
    browse_id_or_url: str,
    cookies: Optional[Cookies] = None,
) -> Dict[str, Any]:
    """Extract a YouTube Music album (`MPREb_...` or `OLAK5uy_...`) with flat track list."""
    check()
    raw = (browse_id_or_url or "").strip()
    if not raw:
        return {"id": "", "title": "", "playlist_id": "", "url": "", "tracks": []}
    if raw.startswith("http://") or raw.startswith("https://"):
        target_url = raw
    elif raw.startswith("OLAK5uy_"):
        target_url = f"https://music.youtube.com/playlist?list={raw}"
    else:
        target_url = f"https://music.youtube.com/browse/{raw}"

    ydl_opts = _extract_options(extract_flat="in_playlist", ignoreerrors=True)
    with yt_dlp.YoutubeDL(ydl_opts) as ydl:
        info = ydl.extract_info(target_url, download=False)
    if not isinstance(info, dict):
        return {"id": raw, "title": "", "playlist_id": "", "url": target_url, "tracks": []}
    tracks: List[Dict[str, Any]] = []
    for idx, entry in enumerate(_entries(info), start=1):
        if not isinstance(entry, dict):
            continue
        vid = str(entry.get("id") or "").strip()
        if is_valid_video_id(vid):
            tracks.append({
                "id": vid,
                "title": str(entry.get("title") or "").strip(),
                "duration": int(entry.get("duration") or 0),
                "position": idx,
                "channel": str(entry.get("channel") or entry.get("uploader") or "").strip(),
                "thumbnail": thumbnail(entry, thumbnail_url(vid)),
                "webpage_url": watch_url(vid),
            })
    return {
        "id": str(info.get("id") or raw),
        "title": str(info.get("title") or "").strip(),
        "playlist_id": str(info.get("id") or ""),
        "url": str(info.get("webpage_url") or target_url),
        "tracks": tracks,
    }


def search_whole_work_videos(
    query: str,
    cookies: Cookies,
    max_results: int = 8,
) -> List[Dict[str, Any]]:
    """Search plain YouTube for single-video recordings of a complete work (Q2 Choice 4)."""
    check()
    clean = (query or "").strip()
    if not clean:
        return []
    rows = search_cached(clean, cookies, max_results, use_ytmusic=False, enrich_missing=False)
    return [dict(row) for row in rows if is_valid_video_id(str(row.get("id") or ""))][:max_results]
