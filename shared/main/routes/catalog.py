from __future__ import annotations

import logging


from flask import Blueprint, jsonify, request

from shared.artist_aliases import primary_deezer_artist
from shared import catalog_resolution, request_scope
from shared.deezer_catalog import (
    duration_seconds,
)
from shared.database import instance_db
from shared.identity.hardening import SCOPE_LIBRARY_WRITE, rate_limit, require_scope
from shared.resolution_confidence import classify_confidence
from shared.main.catalog import acquisition as catalog_acquisition, profiles as catalog_profiles
from shared.main.catalog import search as catalog_service


logger = logging.getLogger(__name__)

catalog_bp = Blueprint("catalog", __name__, url_prefix="")


@catalog_bp.after_request
def collection_references(response):
    from shared.identity.user_context import current_user_id
    if response.status_code == 200 and response.is_json and current_user_id() and (
        request.method == 'GET' or request.path == '/api/catalog/resolve'
    ):
        from shared.collection.items import Collection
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
    """The ranked answer; `stage=quick` gives what is known without waiting for the network."""
    query = catalog_service.clean(request.args.get("q", ""))
    if len(query) < 2:
        return jsonify({"query": query, "items": [], "sections": [], "partial_failures": [], "cached": False})
    limit = min(50, max(1, request.args.get("limit", type=int) or 30))
    types = {x.strip() for x in (request.args.get("type") or "all").split(",") if x.strip()}
    body, cached = catalog_service.search(query, types, limit, quick=request.args.get("stage") == "quick")
    body["cached"] = cached
    return jsonify(body)


@catalog_bp.route("/api/catalog/resolve", methods=["POST"])
@rate_limit("catalog_resolve", limit=80, window_sec=60)
def catalog_resolve():
    from shared.collection.items import Collection
    from shared.identity.user_context import current_user_id

    data = request.get_json(silent=True) or {}
    artist = catalog_service.clean(data.get("artist"))
    title = catalog_service.clean(data.get("title"))
    duration_s = duration_seconds(data.get("duration"))
    if not artist or not title:
        return jsonify({"error": "artist and title are required"}), 400
    external_ids = catalog_acquisition.recording_evidence(data)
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


@catalog_bp.route("/api/catalog/save", methods=["POST"])
@rate_limit("catalog_save", limit=60, window_sec=60)
def catalog_save():
    body, status = catalog_acquisition.save_recording(request.get_json(silent=True) or {})
    return jsonify(body), status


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
    from shared.identity.user_context import require_user_id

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
    from shared.main.catalog.reconciliation import annotate_owned_recordings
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
    from shared.main.catalog.reconciliation import annotate_owned_recordings, reconcile_album
    from shared.collection.library_lifecycle import LibraryPersistenceError
    from shared.main.migration.collections import valid_deezer_id
    from shared.presence.realtime import emit_to_user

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
    from shared.main.migration.collections import valid_deezer_id
    from shared.identity.user_context import require_user_id

    data = request.get_json(silent=True) or {}
    deezer_id = valid_deezer_id(data.get("deezer_id"))
    if not deezer_id:
        return jsonify({"error": "deezer_id is required"}), 400
    try:
        job = catalog_acquisition.download_album(deezer_id, require_user_id())
    except catalog_acquisition.AcquisitionError as exc:
        return jsonify({"error": str(exc)}), exc.status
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
