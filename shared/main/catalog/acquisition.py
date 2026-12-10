"""Acquiring a catalog recording: find its audio, then queue the download.

The service behind `POST /api/catalog/save` and the `download` command
(`shared/main/commands.py`). A recording is named by what the catalog knows
(title, artist, duration, identifiers, the record it is on); its audio is
chosen by `catalog_resolution` and queued only when the match is certain.
"""

from __future__ import annotations

import hashlib
import json
import logging
import re
from typing import Any

from shared import catalog_resolution
from shared.deezer_catalog import duration_seconds, positive_int
from shared.musicbrainz import normalize_recording_mbid
from shared.providers import deezer
from shared.resolution_confidence import classify_confidence
from shared.text_utils import fold_text
from shared.main.catalog import search as catalog_service

logger = logging.getLogger(__name__)


class AcquisitionError(Exception):
    def __init__(self, message: str, status: int = 400):
        super().__init__(message)
        self.status = status


def recording_evidence(data: dict[str, Any]) -> dict[str, str]:
    external = data.get("external_ids")
    if not isinstance(external, dict):
        return {}
    return {
        field: catalog_service.clean(external[field], 80)
        for field in ("deezer_id", "isrc", "musicbrainz_id")
        if isinstance(external.get(field), str) and external[field].strip()
    }


def album_evidence(data: dict[str, Any]) -> dict[str, Any]:
    """The record a song is saved from, when the request names one.

    Without it the download files the song under whatever release YouTube tags
    it with, as its track 1, and an album saved song by song comes apart in the
    library. Nothing here is guessed: absent fields stay absent.
    """
    def text(value: object) -> str:
        return catalog_service.clean(value, 200) if isinstance(value, str) else ""

    album = text(data.get("album"))
    if not album:
        return {}
    evidence: dict[str, Any] = {"album": album}
    album_artist = text(data.get("album_artist"))
    if album_artist:
        evidence["album_artist"] = album_artist
    for key, upper in (("track_number", 999), ("disc_number", 99)):
        value = positive_int(data.get(key), upper)
        if value:
            evidence[key] = value
    year = positive_int(data.get("year"), 9999)
    if year and year >= 1000:
        evidence["year"] = year
    return evidence


def save_recording(data: dict[str, Any]) -> tuple[dict[str, Any], int]:
    """Find the audio of a catalog recording and queue its download; ``(answer, status)``.

    The answer is ``queued`` with the queue id, ``needs_review`` with the
    candidates when the match is not certain, or ``failed`` with a reason.
    `confirm_video_id` skips the search: the listener chose the audio.
    """
    artist = catalog_service.clean(data.get("artist"))
    title = catalog_service.clean(data.get("title"))
    if not artist or not title:
        return {"error": "artist and title are required"}, 400
    duration_s = duration_seconds(data.get("duration"))
    confirm_video_id = catalog_service.clean(data.get("confirm_video_id"), 32) or None
    video_id = confirm_video_id
    candidates: list[dict[str, Any]] = []
    confidence = 1.0
    confidence_reason = "confirmed"

    if not video_id:
        try:
            best, candidates = catalog_resolution.resolve_candidates(
                catalog_service.engine_api()["get_downloader"], artist, title, duration_s,
                external_ids=recording_evidence(data), warm_preview=False,
                recording_ambiguous=data.get("recording_ambiguous") is True,
            )
        except Exception as exc:
            logger.warning("Catalog save resolve failed: %s", exc)
            return {"status": "failed", "reason": "search_error", "candidates": []}, 502
        if not best:
            return {"status": "failed", "reason": "not_found", "candidates": []}, 404
        confidence = float(best.get("confidence") or 0)
        confidence_reason = best.get("confidence_reason") or ""
        if classify_confidence(confidence) != "high":
            return {
                "status": "needs_review",
                "confidence": confidence,
                "confidence_level": classify_confidence(confidence),
                "confidence_reason": confidence_reason,
                "best": best,
                "candidates": candidates,
            }, 200
        video_id = best.get("id")

    external_ids = dict(data.get("external_ids")) if isinstance(data.get("external_ids"), dict) else {}
    musicbrainz_id = normalize_recording_mbid(external_ids.get("musicbrainz_id"))
    external_ids.pop("musicbrainz_id", None)
    if musicbrainz_id:
        external_ids["musicbrainz_id"] = musicbrainz_id

    api = catalog_service.engine_api()
    metadata_evidence = {
        "title": title,
        "artist": artist,
        "catalog_item_id": data.get("catalog_item_id"),
        "source": data.get("source"),
        "external_ids": external_ids,
    }
    if musicbrainz_id:
        # Flatten the identity at the acquisition boundary so every downstream
        # path can consume the same trusted scalar without understanding a
        # catalog response's nested shape.
        metadata_evidence["musicbrainz_id"] = musicbrainz_id
    metadata_evidence.update(album_evidence(data))
    # The client URL and claimed provider are not fetch authority. Revalidate
    # the actual provider record and bind its image to this account/video.
    if re.fullmatch(r'deezer:track:[0-9]+', str(data.get('catalog_item_id') or '')) and data.get('album'):
        try:
            record = deezer.track(data['catalog_item_id'].rsplit(':', 1)[-1])
            album = record.get('album') or {}
            if (fold_text(record.get('title') or '') == fold_text(title)
                    and fold_text((record.get('artist') or {}).get('name') or '') == fold_text(artist)
                    and fold_text(album.get('title') or '') == fold_text(data['album'])):
                from shared.media.artwork_sources import selection
                receipt = selection(video_id, data['catalog_item_id'], deezer.image(album, 'cover'))
                if receipt:
                    metadata_evidence['artwork_selection'] = receipt
        except Exception:
            logger.debug('Catalog artwork verification unavailable; retaining source image', exc_info=True)
    item = {
        "source_type": "ytmusic_search",
        "video_id": video_id,
        "display_title": title,
        "display_artist": artist,
        "thumbnail_url": data.get("cover") or f"https://img.youtube.com/vi/{video_id}/mqdefault.jpg",
        "duration_sec": duration_s,
        "metadata_evidence": metadata_evidence,
        # The row's identity, so a saved row downloaded from here lands as that
        # saved song (see `parse_intake_item`).
        "identity_keys": data.get("identity_keys"),
    }
    parsed, err = api["parse_intake_item"](item)
    if err:
        return {"status": "failed", "reason": err, "candidates": candidates}, 400
    parsed["intake_source"] = parsed.get("source_type")
    parsed["intake_payload_hash"] = hashlib.sha256(
        json.dumps(parsed, sort_keys=True, default=str).encode("utf-8")
    ).hexdigest()
    new_item = api["queue_manager_dl"].add(parsed, user_id=api["user_id"])
    try:
        if not api["queue_manager_dl"].is_processing:
            api["start_downloader_pump"]()
    except Exception:
        pass
    return {
        "status": "queued",
        "queue_id": new_item.get("id"),
        "video_id": video_id,
        "confidence": confidence,
        "confidence_level": "confirmed" if confidence_reason == "confirmed" else classify_confidence(confidence),
        "confidence_reason": confidence_reason,
    }, 200


def download_album(deezer_id: str, user_id: str) -> dict[str, Any]:
    """Download every song on an album the library does not hold yet; the download job.

    The tracklist is read here rather than taken from a page, so what is
    downloaded is the record itself, whole, and nothing a client made up.
    """
    from shared.main.catalog import profiles as catalog_profiles
    from shared.main.migration.collections import album_manifest, start_collection_download

    try:
        profile = catalog_profiles.album_record(deezer_id)
    except Exception as exc:
        logger.info("Album download could not read %s: %s", deezer_id, exc)
        raise AcquisitionError("The album could not be read", 502) from exc
    manifest = album_manifest(deezer_id, profile)
    if not manifest.tracks:
        raise AcquisitionError("The album has no songs", 404)
    return start_collection_download(manifest, catalog_service.library_tracks(), user_id)
