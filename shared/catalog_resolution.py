"""Acquire YouTube candidates once and assess them against each recording."""

from __future__ import annotations

import logging
from typing import Any, Callable, Mapping

from shared.media import preview_cache, preview_streams
from shared.database import DatabaseManager, instance_db
from shared.deezer_catalog import is_ambiguous_recording
from shared.downloader.youtube.ytdlp import Cookies, search_cache_key
from shared.memo import Memo
from shared.resolution_confidence import best_candidate, rerank_cached_resolution
from shared.text_utils import fold_text, match_tokens
from shared.url_utils import validate_youtube_video_id

logger = logging.getLogger(__name__)

_SEARCH_LIMIT = 8
_resolutions: Memo[list[dict[str, Any]]] = Memo(ttl_sec=30, maxsize=128)
CandidateSearch = Callable[[str, str, int], list[dict[str, Any]]]
Resolution = tuple[dict[str, Any], list[dict[str, Any]]]


def recording_ids_from_keys(keys: list[str] | tuple[str, ...]) -> dict[str, str]:
    fields = {"deezer": "deezer_id", "isrc": "isrc", "mb": "musicbrainz_id"}
    ids = {}
    for key in keys:
        provider, _, value = key.partition(":")
        if value and provider in fields:
            ids.setdefault(fields[provider], value)
    return ids


def _query_key(artist: str, title: str, cookies: Cookies | None) -> str:
    return search_cache_key(f"{title} {artist}", cookies, ("candidates", _SEARCH_LIMIT))


def _rank(artist: str, title: str, duration: int | None, rows: list[dict[str, Any]]) -> Resolution:
    if not rows:
        return {}, []
    best, score, reason, ranked = best_candidate(artist, title, duration, rows)
    return {**best, "confidence": score, "confidence_reason": reason, "candidates": ranked}, ranked


def _assess_recording_variant(
    evidence: Mapping[str, Any], artist: str, title: str, duration: int | None,
    best: dict[str, Any], ranked: list[dict[str, Any]],
) -> Resolution:
    """When visible tags tie, prefer audio corroborated by the source record."""
    from shared.providers import deezer

    track_id = str(evidence.get("deezer_id") or "")
    record = {}
    if track_id.isdigit():
        try:
            record = deezer.track(track_id)
        except Exception as exc:
            logger.info("Recording credits unavailable for Deezer track %s: %s", track_id, exc)
    source_title = fold_text(record.get("title"))
    source_artist = record.get("artist")
    source_artist = fold_text(source_artist.get("name")) if isinstance(source_artist, dict) else ""
    if source_title == fold_text(title) and source_artist == fold_text(artist):
        guests = {
            fold_text(row.get("name")) for row in record.get("contributors") or []
            if isinstance(row, dict) and fold_text(row.get("name")) not in ("", source_artist)
        }
        release = record.get("album")
        album = fold_text(release.get("title")) if isinstance(release, dict) else ""
        verified = []
        for candidate in ranked:
            labels = " ".join(str(candidate.get(field) or "") for field in ("title", "channel", "artists"))
            words = " " + " ".join(match_tokens(labels)) + " "
            if guests:
                match = all(" " + " ".join(match_tokens(guest)) + " " in words for guest in guests)
            else:
                match = album and fold_text(candidate.get("album")) == album
            if match:
                verified.append(candidate)
        if verified:
            winner, _ = _rank(artist, title, duration, verified)
            if winner.get("confidence_reason") in {"title_artist", "title_artist_duration"}:
                return {**winner, "candidates": ranked}, ranked

    return {
        **best, "confidence": min(float(best.get("confidence") or 0), 0.65),
        "confidence_reason": "ambiguous_recording",
    }, ranked


def read_legacy_resolution(
    db: DatabaseManager, artist: str, title: str, duration_s: int | None,
) -> dict[str, Any] | None:
    """Reuse old positive entries without rewriting them for another recording."""
    cached = db.get_cached_resolution(artist, title)
    if not cached or not cached.get("id"):
        return None
    if reranked := rerank_cached_resolution(artist, title, duration_s, cached):
        return {**cached, **reranked}
    return cached


def cached_resolution(
    db: DatabaseManager, artist: str, title: str, duration_s: int | None,
    *, cookies: Cookies | None = None, external_ids: Mapping[str, Any] | None = None,
) -> dict[str, Any] | None:
    """Read evidence without scheduling network work.

    Old name-only guesses cannot corroborate an explicitly identified recording.
    """
    rows = db.get_youtube_candidates(_query_key(artist, title, cookies))
    if isinstance(rows, list):
        return _rank(artist, title, duration_s, rows)[0] or None
    if not external_ids:
        return read_legacy_resolution(db, artist, title, duration_s)
    return None


def resolve_upload(
    search: CandidateSearch, artist: str, title: str, duration_s: int | None = None,
    *, cookies: Cookies | None = None, db: DatabaseManager | None = None,
    external_ids: Mapping[str, Any] | None = None, recording_ambiguous: bool = False,
) -> Resolution:
    """Cache source candidates by query, then use each caller's recording evidence.

    Different durations and provider IDs can share the HTTP request. A winner,
    confidence score or rejection belongs to one assessment and is never written
    back as the answer for every other recording with the same spelling.
    """
    db = db if db is not None else instance_db()
    key = _query_key(artist, title, cookies)
    cached = db.get_youtube_candidates(key)
    if not isinstance(cached, list) and not external_ids:
        legacy = read_legacy_resolution(db, artist, title, duration_s)
        if legacy:
            return legacy, legacy.get("candidates") or [legacy]

    def fetch():
        prior = db.get_youtube_candidates(key)
        if isinstance(prior, list):
            return prior
        rows = search(artist, title, _SEARCH_LIMIT)
        db.set_youtube_candidates(key, rows)
        return rows

    rows = cached if isinstance(cached, list) else _resolutions.resolve(f"{db.db_path}:{key}", fetch)
    best, ranked = _rank(artist, title, duration_s, rows)
    if best and external_ids:
        deezer_id = str(external_ids.get("deezer_id") or "")
        if recording_ambiguous or is_ambiguous_recording(deezer_id):
            return _assess_recording_variant(external_ids, artist, title, duration_s, best, ranked)
    return best, ranked


def resolve_candidates(
    get_downloader: Callable[..., Any], artist: str, title: str, duration_s: int | None = None,
    *, external_ids: Mapping[str, Any] | None = None, warm_preview: bool = True,
    recording_ambiguous: bool = False,
) -> Resolution:
    """Station entry point for playback, downloads, Discover, Radio and DJ."""
    db = instance_db()
    dl = get_downloader(open_browser=False).downloader
    cookies = getattr(dl, "cookies", None)
    if not isinstance(cookies, Cookies):
        cookies = None
    best, ranked = resolve_upload(
        dl.search_match_candidates, artist, title, duration_s,
        cookies=cookies, db=db, external_ids=external_ids, recording_ambiguous=recording_ambiguous,
    )
    video = str(best.get("id") or "")
    can_preview = best.get("confidence_reason") not in {"ambiguous_recording", "other_version"}
    if warm_preview and can_preview and validate_youtube_video_id(video) and not preview_streams.is_warm(video):
        _warm_preview_stream_url(get_downloader, video)
    return best, ranked


def _warm_preview_stream_url(get_downloader: Callable[..., Any], video_id: str) -> None:
    try:
        preview_cache.request_prefetch(
            [video_id], download=False,
            resolver=lambda vid: preview_streams.resolve(get_downloader, vid),
        )
    except Exception as exc:  # pragma: no cover — best-effort warm-up
        logger.debug("Catalog resolve: could not queue stream-URL warm for %s: %s", video_id, exc)
