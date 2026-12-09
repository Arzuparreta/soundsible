from __future__ import annotations

import logging
import re
from typing import Any


from flask import Blueprint, jsonify, request

from shared.artist_aliases import primary_deezer_artist
from shared import catalog_resolution, request_scope
from shared.deezer_catalog import (
    duration_seconds,
    positive_int,
)
from shared.database import instance_db
from shared.musicbrainz import normalize_recording_mbid
from shared.providers import deezer
from shared.hardening import SCOPE_LIBRARY_WRITE, rate_limit, require_scope
from shared.resolution_confidence import classify_confidence
from shared.text_utils import (
    fold_text,
)
from shared.main import catalog_profiles
from shared.main import catalog_search as catalog_service


logger = logging.getLogger(__name__)

catalog_bp = Blueprint("catalog", __name__, url_prefix="")


@catalog_bp.after_request
def collection_references(response):
    from shared.user_context import current_user_id
    if response.status_code == 200 and response.is_json and current_user_id() and (
        request.method == 'GET' or request.path == '/api/catalog/resolve'
    ):
        from shared.collection import Collection
        # Decode the response, not a shallow copy of a cached provider body.
        # Account references must never be retained in a provider's cache.
        body = Collection().annotate_catalog(response.get_json())
        response.set_data(jsonify(body).get_data())
        response.headers['Cache-Control'] = 'private, no-cache'
        response.vary.update(('Cookie', 'X-Soundsible-Admin-Token'))
    return response


@catalog_bp.route("/api/catalog/search", methods=["GET"])
@rate_limit("catalog_search", limit=120, window_sec=60)
def catalog_search():
    query = catalog_service.clean(request.args.get("q", ""))
    if len(query) < 2:
        return jsonify({"query": query, "items": [], "sections": [], "partial_failures": [], "cached": False})
    limit = min(50, max(1, request.args.get("limit", type=int) or 30))
    types = {x.strip() for x in (request.args.get("type") or "all").split(",") if x.strip()}
    body, cached = catalog_service.cached_search(query, types, limit)
    body["cached"] = cached
    return jsonify(body)


@catalog_bp.route("/api/catalog/resolve", methods=["POST"])
@rate_limit("catalog_resolve", limit=80, window_sec=60)
def catalog_resolve():
    from shared.collection import Collection
    from shared.user_context import current_user_id

    data = request.get_json(silent=True) or {}
    artist = catalog_service.clean(data.get("artist"))
    title = catalog_service.clean(data.get("title"))
    duration_s = duration_seconds(data.get("duration"))
    if not artist or not title:
        return jsonify({"error": "artist and title are required"}), 400
    external_ids = _recording_evidence(data)
    deezer_id = external_ids.get("deezer_id")
    if deezer_id and current_user_id() and (owned := Collection().owned_deezer_recording(deezer_id)):
        item_id, video_id = owned
        return jsonify({
            "status": "resolved", "video_id": video_id, "item_id": item_id,
            "confidence": 1.0, "confidence_level": "high", "confidence_reason": "owned_recording",
            "best": None, "candidates": [],
        })
    try:
        best, candidates = catalog_resolution.resolve_candidates(
            catalog_service.engine_api()["get_downloader"], artist, title, duration_s,
            external_ids=external_ids, recording_ambiguous=data.get("recording_ambiguous") is True,
        )
    except Exception as exc:
        logger.warning("Catalog resolve failed: %s", exc)
        return jsonify({"status": "failed", "reason": "search_error", "candidates": []}), 502
    if not best:
        return jsonify({"status": "failed", "reason": "not_found", "candidates": []}), 404
    score = float(best.get("confidence") or 0)
    needs_review = best.get("confidence_reason") in {"ambiguous_recording", "other_version"}
    return jsonify({
        "status": "needs_review" if needs_review else "resolved",
        "video_id": None if needs_review else best.get("id"),
        "confidence": score,
        "confidence_level": classify_confidence(score),
        "confidence_reason": best.get("confidence_reason"),
        "best": best,
        "candidates": candidates,
    })


def _recording_evidence(data: dict[str, Any]) -> dict[str, str]:
    external = data.get("external_ids")
    if not isinstance(external, dict):
        return {}
    return {
        field: catalog_service.clean(external[field], 80)
        for field in ("deezer_id", "isrc", "musicbrainz_id")
        if isinstance(external.get(field), str) and external[field].strip()
    }


def _album_evidence(data: dict[str, Any]) -> dict[str, Any]:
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


@catalog_bp.route("/api/catalog/save", methods=["POST"])
@rate_limit("catalog_save", limit=60, window_sec=60)
def catalog_save():
    data = request.get_json(silent=True) or {}
    artist = catalog_service.clean(data.get("artist"))
    title = catalog_service.clean(data.get("title"))
    if not artist or not title:
        return jsonify({"error": "artist and title are required"}), 400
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
                external_ids=_recording_evidence(data), warm_preview=False,
                recording_ambiguous=data.get("recording_ambiguous") is True,
            )
        except Exception as exc:
            logger.warning("Catalog save resolve failed: %s", exc)
            return jsonify({"status": "failed", "reason": "search_error", "candidates": []}), 502
        if not best:
            return jsonify({"status": "failed", "reason": "not_found", "candidates": []}), 404
        confidence = float(best.get("confidence") or 0)
        confidence_reason = best.get("confidence_reason") or ""
        if classify_confidence(confidence) != "high":
            return jsonify({
                "status": "needs_review",
                "confidence": confidence,
                "confidence_level": classify_confidence(confidence),
                "confidence_reason": confidence_reason,
                "best": best,
                "candidates": candidates,
            })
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
    metadata_evidence.update(_album_evidence(data))
    # The client URL and claimed provider are not fetch authority. Revalidate
    # the actual provider record and bind its image to this account/video.
    if re.fullmatch(r'deezer:track:[0-9]+', str(data.get('catalog_item_id') or '')) and data.get('album'):
        try:
            record = deezer.track(data['catalog_item_id'].rsplit(':', 1)[-1])
            album = record.get('album') or {}
            if (fold_text(record.get('title') or '') == fold_text(title)
                    and fold_text((record.get('artist') or {}).get('name') or '') == fold_text(artist)
                    and fold_text(album.get('title') or '') == fold_text(data['album'])):
                from shared.artwork_sources import selection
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
        return jsonify({"status": "failed", "reason": err, "candidates": candidates}), 400
    import hashlib
    import json as _json

    parsed["intake_source"] = parsed.get("source_type")
    parsed["intake_payload_hash"] = hashlib.sha256(
        _json.dumps(parsed, sort_keys=True, default=str).encode("utf-8")
    ).hexdigest()
    new_item = api["queue_manager_dl"].add(parsed, user_id=api["user_id"])
    try:
        if not api["queue_manager_dl"].is_processing:
            api["start_downloader_pump"]()
    except Exception:
        pass
    return jsonify({
        "status": "queued",
        "queue_id": new_item.get("id"),
        "video_id": video_id,
        "confidence": confidence,
        "confidence_level": "confirmed" if confidence_reason == "confirmed" else classify_confidence(confidence),
        "confidence_reason": confidence_reason,
    })


# ──────────────────────────────────────────────────────────────────────────
# Artist & Album profile endpoints (native pages)
# ──────────────────────────────────────────────────────────────────────────








@catalog_bp.route("/api/catalog/artist/discography", methods=["GET"])
@rate_limit("catalog_artist_discography", limit=30, window_sec=60)
def catalog_artist_discography():
    """An artist's albums, singles and EPs as one list of songs, each once."""
    from shared.main.migration.collections import valid_deezer_id

    deezer_id = primary_deezer_artist(valid_deezer_id(request.args.get("deezer_id")) or "")
    if not deezer_id:
        return jsonify({"error": "deezer_id is required"}), 400
    try:
        body, _cached = catalog_profiles.artist_discography(deezer_id)
    except Exception as exc:
        logger.info("Discography of %s could not be read: %s", deezer_id, exc)
        return jsonify({"error": "The discography could not be read"}), 502
    return jsonify(body)


@catalog_bp.route("/api/catalog/artist/download", methods=["POST"])
@require_scope(SCOPE_LIBRARY_WRITE, allow_trusted_network=True)
@rate_limit("catalog_artist_download", limit=10, window_sec=60)
def catalog_artist_download():
    """Download an artist's albums, singles and EPs: every song the library lacks."""
    from shared.main.migration.collections import artist_manifest, start_collection_download, valid_deezer_id
    from shared.user_context import require_user_id

    data = request.get_json(silent=True) or {}
    deezer_id = primary_deezer_artist(valid_deezer_id(data.get("deezer_id")) or "")
    if not deezer_id:
        return jsonify({"error": "deezer_id is required"}), 400
    try:
        discography, _cached = catalog_profiles.artist_discography(deezer_id)
    except Exception as exc:
        logger.info("Artist download could not read %s: %s", deezer_id, exc)
        return jsonify({"error": "The discography could not be read"}), 502
    manifest = artist_manifest(deezer_id, discography)
    if not manifest.tracks:
        return jsonify({"error": "The artist has no songs"}), 404
    job = start_collection_download(manifest, catalog_service.library_tracks(), require_user_id())
    return jsonify({"job": job}), 202


@catalog_bp.route("/api/catalog/artist/download", methods=["GET"])
@rate_limit("catalog_artist_download_status", limit=240, window_sec=60)
def catalog_artist_download_status():
    """The latest download of an artist's discography, song by song, or null."""
    from shared.main.migration.collections import artist_provider, collection_job, valid_deezer_id

    deezer_id = primary_deezer_artist(valid_deezer_id(request.args.get("deezer_id")) or "")
    if not deezer_id:
        return jsonify({"error": "deezer_id is required"}), 400
    return jsonify({"job": collection_job(artist_provider(deezer_id))})


@catalog_bp.route("/api/catalog/artist", methods=["GET"])
@rate_limit("catalog_artist", limit=60, window_sec=60)
def catalog_artist():
    name = catalog_service.clean(request.args.get("name", ""), 200)
    if len(name) < 1:
        return jsonify({"error": "name is required"}), 400
    deezer_id = catalog_service.clean(request.args.get("deezer_id", ""), 32) or None

    body, cached = catalog_profiles.artist_profile(name, deezer_id)
    body["cached"] = cached
    return jsonify(body)


@catalog_bp.route("/api/catalog/album", methods=["GET"])
@rate_limit("catalog_album", limit=60, window_sec=60)
def catalog_album():
    from shared.main.catalog_reconciliation import annotate_owned_recordings
    name = catalog_service.clean(request.args.get("name", ""), 200)
    if len(name) < 1:
        return jsonify({"error": "name is required"}), 400
    artist = catalog_service.clean(request.args.get("artist", ""), 200) or None
    deezer_id = catalog_service.clean(request.args.get("deezer_id", ""), 32) or None
    artist_deezer_id = catalog_service.clean(request.args.get("artist_deezer_id", ""), 32)

    body, cached = catalog_profiles.album_profile(name, artist, deezer_id, artist_deezer_id)
    body["cached"] = cached
    return jsonify(annotate_owned_recordings(body, catalog_service.library_tracks(), instance_db()))


@catalog_bp.route("/api/catalog/album/reconcile", methods=["POST"])
@require_scope(SCOPE_LIBRARY_WRITE, allow_trusted_network=True)
@rate_limit("catalog_album_reconcile", limit=30, window_sec=60)
def catalog_album_reconcile():
    """Repair verified orphan recordings from an authoritative album listing."""
    from shared.main.catalog_reconciliation import annotate_owned_recordings, reconcile_album
    from shared.library_lifecycle import LibraryPersistenceError
    from shared.main.migration.collections import valid_deezer_id
    from shared.realtime import emit_to_user

    data = request.get_json(silent=True) or {}
    deezer_id = valid_deezer_id(data.get('deezer_id'))
    if not deezer_id:
        return jsonify({'error': 'deezer_id is required'}), 400
    try:
        # Never accept release metadata or a local track id from the caller.
        profile = catalog_profiles.album_record(deezer_id)
    except Exception as exc:
        logger.info('Album reconciliation could not read %s: %s', deezer_id, exc)
        return jsonify({'error': 'The album could not be read'}), 502
    lib = catalog_service.engine_api()['get_library']()
    db = instance_db()
    try:
        updated = reconcile_album(lib, profile['tracklist'], db)
    except LibraryPersistenceError as exc:
        return jsonify({'error': str(exc), 'code': exc.code}), exc.status
    if updated:
        request_scope.invalidate('catalog_library')
        catalog_service.album_memo.clear()
        catalog_service.artist_memo.clear()
        catalog_service.catalog_memo.clear()
        emit_to_user('library_updated')
    profile.update(deezer_id=deezer_id, resolved=True, cached=False, partial_failures=[])
    return jsonify(annotate_owned_recordings(profile, lib.metadata.tracks if lib.metadata else [], db))


@catalog_bp.route("/api/catalog/album/download", methods=["POST"])
@require_scope(SCOPE_LIBRARY_WRITE, allow_trusted_network=True)
@rate_limit("catalog_album_download", limit=20, window_sec=60)
def catalog_album_download():
    """Download every song on an album that the library does not hold yet.

    The tracklist is read here rather than taken from the page, so what is
    downloaded is the record itself, whole, and nothing a client made up.
    """
    from shared.main.migration.collections import album_manifest, start_collection_download, valid_deezer_id
    from shared.user_context import require_user_id

    data = request.get_json(silent=True) or {}
    deezer_id = valid_deezer_id(data.get("deezer_id"))
    if not deezer_id:
        return jsonify({"error": "deezer_id is required"}), 400
    try:
        profile = catalog_profiles.album_record(deezer_id)
    except Exception as exc:
        logger.info("Album download could not read %s: %s", deezer_id, exc)
        return jsonify({"error": "The album could not be read"}), 502
    manifest = album_manifest(deezer_id, profile)
    if not manifest.tracks:
        return jsonify({"error": "The album has no songs"}), 404
    job = start_collection_download(manifest, catalog_service.library_tracks(), require_user_id())
    return jsonify({"job": job}), 202


@catalog_bp.route("/api/catalog/album/download", methods=["GET"])
@rate_limit("catalog_album_download_status", limit=240, window_sec=60)
def catalog_album_download_status():
    """The latest download of an album, song by song, or null."""
    from shared.main.migration.collections import album_provider, collection_job, valid_deezer_id

    deezer_id = valid_deezer_id(request.args.get("deezer_id"))
    if not deezer_id:
        return jsonify({"error": "deezer_id is required"}), 400
    return jsonify({"job": collection_job(album_provider(deezer_id))})

