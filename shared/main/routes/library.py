from shared.collection.library_lifecycle import serialized
from hashlib import sha256
"""
Library, metadata, playlists, favourites, and cover routes.
"""

import logging
from urllib.parse import unquote

from flask import Blueprint, request, jsonify
from shared.main.collection import saved_songs, sync
from shared.identity.hardening import (
    SCOPE_ADMIN_DANGEROUS, SCOPE_LIBRARY_WRITE, rate_limit, require_library_read, require_scope,
)
from shared.identity.user_context import require_user_id

from shared.media.loudness import annotate_tracks

logger = logging.getLogger(__name__)

library_bp = Blueprint("library", __name__, url_prefix="")


@library_bp.after_request
def collection_contract(response):
    response.headers['X-Soundsible-Collection'] = 'true'
    response.headers.add('Access-Control-Expose-Headers', 'ETag, X-Soundsible-Collection')
    return response


def _lyrics_payload(
    record=None,
    *,
    cached=False,
    status=None,
    source_kind=None,
    audio_duration=None,
    offset_ms=None,
    enriching=False,
):
    """What a player needs to show lyrics, and whether their timing can be trusted.

    ``timing_safe`` says whether timed lines can be followed as they are: the
    upload is a class whose timeline matches the album's, and the recording is
    as long as the one the lines were written for.

    The two failures are answered differently. An upload whose class does not
    vouch for its timeline (a lyric video, anything unverified) is no evidence
    of a mismatch, only of not knowing, so its timed lines are withheld and the
    plain text shows — asking every such stream to be aligned by hand would be
    noise. A recording of another length *is* evidence, so its lines are sent,
    flagged, for the listener to line up with a tap. ``offset_ms`` is that
    correction, if one was made.
    """
    from shared.main.lyrics import display_provider, has_text, parse_rich_synced, synced_timing_fits
    from shared.music_identity import synced_lyrics_safe

    if status is None:
        status = "ready" if has_text(record) else "not_found"
    synced_duration = record.get("synced_duration") if record else None
    vouched = source_kind is None or synced_lyrics_safe(str(source_kind))
    rich_synced = parse_rich_synced(record.get("rich_synced")) if record and vouched else None
    rich_duration = rich_synced.get("dur") if isinstance(rich_synced, dict) else None
    effective_duration = rich_duration if (rich_synced and rich_duration) else synced_duration
    timing_safe = vouched and synced_timing_fits(audio_duration, effective_duration)
    return {
        "status": status,
        "synced": record.get("synced") if record and vouched else None,
        "rich_synced": rich_synced,
        "plain": record.get("plain") if record else None,
        "instrumental": bool(record and record.get("instrumental")),
        "cached": cached,
        "pending": status == "pending",
        "enriching": bool(enriching) and vouched,
        "timing_safe": timing_safe,
        "synced_duration": effective_duration,
        "offset_ms": offset_ms,
        # Who to credit beside the lines; lrc.red's terms ask for a link to it.
        "provider": display_provider(record, include_rich=vouched),
    }


def _playlist_mutation_response(metadata, status: str = "success"):
    """Stable shape for web client: playlists plus library settings (e.g. playlist_covers)."""
    return jsonify({"status": status, "playlists": metadata.playlists, "settings": metadata.settings})


def _commit_playlists(api, lib, metadata):
    """Persist a playlist change and answer with the map the engine now holds.

    A save can be refused — the canonical library moved under this snapshot, so
    writing it would undo somebody else's change. Echoing the mutated map back
    after that is worse than an error: the client renders a playlist the engine
    will not serve, and the next library sync quietly takes the song away
    again. Say it did not happen, so the client can say so too and retry.
    """
    if not lib._save_metadata(metadata=metadata):
        from shared.collection.library_lifecycle import LibraryPersistenceError
        raise LibraryPersistenceError(getattr(lib, "last_save_error", "library_conflict"))
    api["emit_to_user"]("library_updated")
    return _playlist_mutation_response(metadata)


def _get_api():
    """Lazy import from shared.api to avoid circular imports; returns a dict of core helpers and singletons."""
    from shared.api import is_trusted_network
    from shared.collection.user_cores import (
        get_library,
        get_track_by_id,
        ensure_library_metadata,
        get_favourites_manager,
        favourite_library_ids,
    )
    from shared.collection.library_tasks import mark_track_metadata_updated
    from shared.presence.realtime import socketio, emit_to_user
    from shared.acquisition.download_pump import get_downloader
    from shared.collection.models import LibraryMetadata
    return {
        "get_library": get_library,
        "get_track_by_id": get_track_by_id,
        "mark_track_metadata_updated": mark_track_metadata_updated,
        "ensure_library_metadata": ensure_library_metadata,
        "socketio": socketio,
        "emit_to_user": emit_to_user,
        "get_downloader": get_downloader,
        "favourites_manager": get_favourites_manager(),
        "favourite_library_ids": favourite_library_ids,
        "is_trusted_network": is_trusted_network,
        "LibraryMetadata": LibraryMetadata,
    }


def _library_response(response, revision):
    response.set_etag(revision, weak=True)
    response.headers["Cache-Control"] = "private, no-cache"
    response.vary.update(("Cookie", "X-Soundsible-Admin-Token"))
    if request.if_none_match.contains_weak(revision):
        response.status_code = 304
        response.set_data(b"")
    return response


def _held_revision(user_id, fingerprint, dependencies):
    from shared.main.collection.library_revision import validator_key, validators

    cached = validators.get(validator_key(user_id, fingerprint, dependencies))
    return cached if cached and request.if_none_match.contains_weak(cached) else None


def _try_fast_library_response(db, artwork, user_id, base):
    """Answer conditional 304s or verified journal deltas without loading all tracks."""
    from flask import Response
    from shared.main.collection import library_incremental

    try:
        source, read_stamp, has_tracks = db.public_read_state()
        state = library_incremental.prepare(source, artwork)
        if state is not None:
            revision = library_incremental.revision_for(user_id, state)
            if request.if_none_match.contains_weak(revision):
                return _library_response(Response(), revision), state
            if base:
                partial = library_incremental.try_delta(db, artwork, user_id, base, state)
                if partial is not None:
                    return partial, state
        elif read_stamp is not None and request.if_none_match:
            dependencies_now = sync.annotation_revisions(artwork) if has_tracks else ()
            held = _held_revision(user_id, read_stamp, dependencies_now)
            if held:
                return _library_response(Response(), held), None
        return None, state
    except Exception:
        logger.debug("Incremental library read unavailable; using full snapshot", exc_info=True)
        return None, None


def _prepare_incremental_state(source, artwork, previous=None):
    from shared.main.collection import library_incremental

    if previous is not None and previous["source"] == source:
        return previous
    try:
        return library_incremental.prepare(source, artwork)
    except Exception:
        return None


def _finalize_content_library_response(
    payload, user_id, artwork, base, wants_delta, dependencies, snapshot_fingerprint, loudness_ok
):
    """Serve content-hashed ETag validation and legacy row-hash deltas when journal proofs cannot."""
    from shared.main.collection.library_revision import validator_key, validators

    tracks = payload.get("tracks") or []
    response = None
    signature = None
    if base:
        from shared.main.collection.library_serialization import compact_signature
        signature = compact_signature(payload, user_id)
    if signature is None:
        response = jsonify(payload)
        digest = sha256(user_id.encode() + b"\0")
        digest.update(response.get_data())
        revision, full_size = digest.hexdigest(), len(response.get_data())
    else:
        revision, full_size = signature
    if dependencies is not None and snapshot_fingerprint is not None and loudness_ok is True:
        try:
            # Cache only the detached content under an unchanged annotation token.
            current_dependencies = sync.annotation_revisions(artwork) if tracks else ()
            if current_dependencies == dependencies:
                validators.put(validator_key(user_id, snapshot_fingerprint, dependencies), revision)
        except Exception:
            pass
    if wants_delta:
        try:
            from shared.main.collection.library_deltas import exchange
            delta = exchange(user_id, revision, payload, base)
            if delta is not None:
                candidate = jsonify(delta)
                if len(candidate.get_data()) < full_size:
                    candidate.headers["Cache-Control"] = "private, no-store"
                    return candidate
        except Exception:
            logger.debug("Library delta history unavailable; sending full snapshot", exc_info=True)
    if response is None:
        response = jsonify(payload)
    return _library_response(response, revision)


@library_bp.route("/api/library", methods=["GET"])
def get_library():
    from flask import Response
    from shared.main.collection import library_incremental
    from shared.main.collection.library_revision import fingerprint
    from shared.media.artwork import artwork_store
    from shared.database import DatabaseManager
    from shared.identity.user_context import current_user_id

    lib = _get_api()["get_library"]()
    artwork = artwork_store()
    user_id = current_user_id() or ""
    wants_delta = request.args.get("delta") == "1"
    base = request.args.get("since") if wants_delta else None
    if base and len(base) > 128:
        base = None

    db = getattr(lib, "db", None)
    payload = state = dependencies = stamp = None
    if isinstance(db, DatabaseManager):
        if request.if_none_match or base:
            fast_response, state = _try_fast_library_response(db, artwork, user_id, base)
            if fast_response is not None:
                return fast_response
        payload, source, stamp = db.public_snapshot()
        state = _prepare_incremental_state(source, artwork, state)

    if payload is None:
        lib.refresh_if_stale()
        if not lib.metadata:
            lib.sync_library()
            if isinstance(db, DatabaseManager):
                payload, source, stamp = db.public_snapshot()
                state = _prepare_incremental_state(source, artwork)

    if payload is None:
        if not lib.metadata:
            return jsonify({"error": "Library not loaded"}), 404
        try:
            dependencies = sync.annotation_revisions(artwork) if lib.metadata.tracks else ()
            if request.if_none_match:
                held = _held_revision(user_id, fingerprint(lib.metadata), dependencies)
                if held:
                    return _library_response(Response(), held)
        except Exception:
            dependencies = None
        payload = lib.metadata.to_public_dict()

    snapshot_fingerprint = stamp
    if stamp is not None:
        try:
            dependencies = sync.annotation_revisions(artwork) if payload["tracks"] else ()
        except Exception:
            dependencies = None
    elif dependencies is not None:
        try:
            snapshot_fingerprint = fingerprint(payload)
        except Exception:
            pass

    tracks = payload.get("tracks") or []
    loudness_ok = annotate_tracks(tracks)
    artwork.annotate(tracks)
    if state is not None and loudness_ok is True:
        try:
            if library_incremental.annotations_current(artwork, state):
                revision = library_incremental.revision_for(user_id, state)
                if wants_delta and tracks:
                    try:
                        digests = library_incremental.header_digests({k: v for k, v in payload.items() if k != "tracks"})
                        library_incremental.remember(user_id, revision, state, digests)
                    except Exception:
                        logger.debug("Incremental base unavailable; sending full snapshot", exc_info=True)
                return _library_response(jsonify(payload), revision)
        except Exception:
            logger.debug("Annotation state changed; using content validation", exc_info=True)

    return _finalize_content_library_response(
        payload, user_id, artwork, base, wants_delta, dependencies, snapshot_fingerprint, loudness_ok
    )


@library_bp.route("/api/library/youtube-ids", methods=["GET"])
def get_library_youtube_ids():
    api = _get_api()
    lib = api["get_library"]()
    lib.refresh_if_stale()
    if not lib.metadata:
        lib.sync_library()
    if not lib.metadata:
        return jsonify({"youtube_ids": [], "youtube_to_track_id": {}})
    youtube_ids = []
    youtube_to_track_id = {}
    for t in lib.metadata.tracks:
        yt_id = getattr(t, "youtube_id", None)
        if yt_id and isinstance(yt_id, str) and len(yt_id) == 11:
            youtube_ids.append(yt_id)
            youtube_to_track_id[yt_id] = t.id
    return jsonify({"youtube_ids": youtube_ids, "youtube_to_track_id": youtube_to_track_id})


@library_bp.route("/api/library/sync", methods=["POST"])
@require_scope(SCOPE_LIBRARY_WRITE, allow_trusted_network=True)
@rate_limit("library_sync", limit=20, window_sec=60)
def sync_library():
    api = _get_api()
    lib = api["get_library"]()
    success = lib.sync_library()
    if success:
        api["emit_to_user"]("library_updated")
    return jsonify({"status": "success" if success else "failed"})


@library_bp.route("/api/library/scan", methods=["GET"])
@require_scope(SCOPE_LIBRARY_WRITE, allow_trusted_network=True)
@rate_limit("library_scan_status", limit=120, window_sec=60)
def library_scan_status():
    from shared.api.library_scan import library_scan_service

    return jsonify(library_scan_service.status(require_user_id()))


@library_bp.route("/api/library/scan", methods=["POST"])
@require_scope(SCOPE_LIBRARY_WRITE, allow_trusted_network=True)
@rate_limit("library_scan_start", limit=20, window_sec=60)
def start_library_scan():
    from shared.api.library_scan import library_scan_service

    api = _get_api()
    library = api["get_library"]()
    data = request.get_json(silent=True) or {}
    if not isinstance(data, dict):
        return jsonify({"error": "request body must be an object", "code": "invalid_scan_path"}), 400
    requested_path = data.get("path")
    if requested_path is not None and not isinstance(requested_path, str):
        return jsonify({"error": "path must be a string", "code": "invalid_scan_path"}), 400
    try:
        roots = library_scan_service.resolve_roots(library, requested_path)
    except ValueError as exc:
        return jsonify({"error": str(exc), "code": "invalid_scan_path"}), 400
    return jsonify(library_scan_service.start(require_user_id(), roots)), 202


@library_bp.route("/api/library/tracks/<track_id>", methods=["DELETE"])
@require_scope(SCOPE_LIBRARY_WRITE, allow_trusted_network=True)
@rate_limit("library_delete_track", limit=30, window_sec=60)
def delete_track_from_library(track_id):
    api = _get_api()
    lib = api["get_library"]()
    track = api["get_track_by_id"](lib, track_id)
    if not track:
        return jsonify({"error": "Track not found"}), 404
    logger.info("API: Deleting track %s (%s)...", track.title, track_id)
    success = lib.delete_track(track)
    if success:
        # The download pool's catalog is shared. A personal removal must not remove
        # an object still owned by another account; cleanup reconciles it later.
        api["emit_to_user"]("library_updated")
        return jsonify({"status": "success"})
    from shared.collection.library_lifecycle import LibraryPersistenceError
    raise LibraryPersistenceError(getattr(lib, "last_save_error", None))


@library_bp.route("/api/library/collection/<item_id>", methods=["DELETE"], defaults={"keep_saved": False})
@library_bp.route("/api/library/collection/<item_id>/download", methods=["DELETE"], defaults={"keep_saved": True})
@require_scope(SCOPE_LIBRARY_WRITE, allow_trusted_network=True)
@rate_limit("library_delete_item", limit=30, window_sec=60)
def delete_collection_item(item_id, keep_saved):
    api = _get_api()
    try:
        retired = api["get_library"]().remove_collection_item(item_id, keep_saved=keep_saved)
    except ValueError as exc:
        return jsonify(error=str(exc)), 409
    if retired is None:
        return jsonify(error="Song not found"), 404
    api["emit_to_user"]("library_updated")
    return jsonify(status="success", retired_file_ids=retired)


@library_bp.route("/api/library/wipe", methods=["POST"])
@require_scope(SCOPE_ADMIN_DANGEROUS, allow_trusted_network=True)
@rate_limit("library_wipe", limit=3, window_sec=300)
def wipe_library():
    api = _get_api()
    data = request.get_json(silent=True) or {}
    if data.get("confirm") not in ("CONFIRM", "confirm"):
        return jsonify({"error": "Body must include confirm: 'CONFIRM' or 'confirm'"}), 400
    try:
        lib = api["get_library"]()
        success = lib.nuke_library()
        if not success:
            return jsonify({"error": "Wipe failed"}), 500
        api["emit_to_user"]("library_updated")
        return jsonify({"status": "success"})
    except Exception as e:
        logger.exception("API: Library wipe error: %s", e)
        return jsonify({"error": "Wipe failed"}), 500


@library_bp.route("/api/library/search", methods=["GET"])
def search_library():
    api = _get_api()
    lib = api["get_library"]()
    query = request.args.get("q", "").lower()
    results = lib.search(query)
    tracks = [t.to_dict() for t in results[:50]]
    annotate_tracks(tracks)
    return jsonify(tracks)


@library_bp.route("/api/library/purge-missing", methods=["POST"])
@require_scope(SCOPE_LIBRARY_WRITE, allow_trusted_network=True)
@rate_limit("library_purge_missing", limit=10, window_sec=300)
def purge_missing_library_tracks():
    """
    Remove library entries for tracks whose audio files no longer exist locally
    (and, if a cloud provider is configured, have no corresponding remote object).
    Restricted to trusted networks (Home/Tailscale).
    """
    api = _get_api()
    lib = api["get_library"]()
    lib.refresh_if_stale()
    if not lib.metadata:
        lib.sync_library()
    if not lib.metadata:
        return jsonify({"error": "Library not loaded"}), 404

    summary = lib.purge_missing_tracks()
    api["emit_to_user"]("library_updated")
    return jsonify({"status": "success", **summary})


def _kick_enrichment(db, cache_key, artist, title, album, duration, record, *, persist=True):
    """Start or poll Phase 2 word/syllable enrichment without blocking playback.

    Returns ``(updated_record, is_enriching)``. When persisted, completion
    settles the DB row itself so a client that never comes back still benefits
    on the next play.
    """
    from shared.main.lyrics import poll_enrichment, record_text, settle_enrichment, worth_enriching
    from shared.main.lyrics import cached as lyrics_cached

    if not worth_enriching(record):
        return record, False
    ref_text = record_text(record)
    if persist and cache_key:
        def on_done(found):
            settle_enrichment(db, cache_key, found)

        def needed():
            return worth_enriching(lyrics_cached(db, cache_key))

        status, found = poll_enrichment(
            artist,
            title,
            album,
            duration,
            reference_text=ref_text,
            existing_source=record.get("source"),
            on_complete=on_done,
            needed=needed,
        )
        if status == "settled":
            return lyrics_cached(db, cache_key) or record, False
        if status == "complete" and found is not None:
            settle_enrichment(db, cache_key, found)
            return lyrics_cached(db, cache_key) or {**record, **found}, False
        return record, status == "pending"

    status, found = poll_enrichment(
        artist,
        title,
        album,
        duration,
        reference_text=ref_text,
        existing_source=record.get("source"),
    )
    if status == "complete" and found is not None:
        return {**record, **found}, False
    return record, status == "pending"


@library_bp.route("/api/library/tracks/<track_id>/lyrics", methods=["GET"])
@rate_limit("library_lyrics", limit=60, window_sec=60)
def get_track_lyrics(track_id):
    """Lyrics for a library track: served from the local cache when present,
    otherwise fetched (LRCLIB, then lrc.red, then NetEase) and cached, with
    non-blocking Phase 2 syllable/word enrichment."""
    api = _get_api()
    lib = api["get_library"]()
    track = api["get_track_by_id"](lib, track_id)
    if not track:
        return jsonify({"error": "Track not found"}), 404

    return _track_lyrics(track, refresh=request.args.get("refresh") in ("1", "true"))


def _track_lyrics(track, *, refresh=False):
    from shared.database import instance_db
    from shared.main.lyrics import audio_key, poll_lyrics, settle_upgrade, store, worth_looking_up_again
    from shared.main.lyrics import cached as lyrics_cached

    track_id = track.id
    db = instance_db()
    offset_ms = db.get_lyrics_offset(audio_key(getattr(track, "youtube_id", None), track.id))

    def payload(record, cached=False, enriching=False):
        return _lyrics_payload(
            record, cached=cached, audio_duration=track.duration, offset_ms=offset_ms, enriching=enriching,
        ), 200

    def serve_with_enrichment(record, cached=False):
        updated, enriching = _kick_enrichment(
            db, track_id, track.artist, track.title, track.album, track.duration, record, persist=True,
        )
        return payload(updated, cached=cached, enriching=enriching)

    cached = None if refresh else lyrics_cached(db, track_id)
    if cached and not worth_looking_up_again(cached, track.duration):
        return serve_with_enrichment(cached, cached=True)

    # Lyrics an older resolver left without timing that fits are looked up
    # once more. They are served while that runs, and whenever the provider
    # cannot answer; the player therefore does not come back for the answer,
    # so the lookup settles the row itself when it lands.
    settle = needed = None
    if cached:
        def settle(found, held=cached):
            if found is not None:
                settle_upgrade(db, track_id, held, found)

        # The lookup may have settled the row and been forgotten since it was
        # read above; then there is nothing left to look up.
        def needed():
            return worth_looking_up_again(lyrics_cached(db, track_id), track.duration)
    lookup_status, record = poll_lyrics(
        track.artist, track.title, track.album, track.duration, on_complete=settle, needed=needed,
    )
    if lookup_status == "settled":
        return serve_with_enrichment(lyrics_cached(db, track_id) or cached, cached=True)
    if lookup_status != "complete":
        if cached:
            return payload(cached, cached=True)
        return _lyrics_payload(status="pending"), 202
    if record is None:
        if cached:
            return payload(cached, cached=True)
        # Provider unreachable: don't cache, let a later request retry.
        return _lyrics_payload(status="unavailable"), 200
    if cached:
        served = settle_upgrade(db, track_id, cached, record)
        return serve_with_enrichment(served, cached=served is not record)
    store(db, track_id, record)
    return serve_with_enrichment(record, cached=False)


@library_bp.route("/api/lyrics", methods=["GET"])
@rate_limit("lyrics_lookup", limit=60, window_sec=60)
def get_lyrics_by_metadata():
    """Lyrics lookup by metadata, for tracks not in the library (previews).
    Saved previews may opt into a persistent cache keyed by their normalized
    metadata; cold provider work runs through the bounded coordinator."""
    artist = (request.args.get("artist") or "").strip()
    title = (request.args.get("title") or "").strip()
    album = (request.args.get("album") or "").strip() or None
    source_kind = (request.args.get("source_kind") or "").strip() or None
    youtube_id = (request.args.get("youtube_id") or "").strip() or None
    try:
        duration = int(request.args.get("duration") or 0) or None
    except ValueError:
        duration = None
    if not artist or not title:
        return jsonify({"error": "artist and title are required"}), 400

    return _metadata_lyrics(
        artist, title, album, duration, source_kind, youtube_id,
        persist=request.args.get("persist") in ("1", "true"),
        refresh=request.args.get("refresh") in ("1", "true"),
    )


def _metadata_lyrics(artist, title, album, duration, source_kind, youtube_id, *, persist=False, refresh=False):
    from shared.database import instance_db
    from shared.main.lyrics import audio_key, metadata_cache_key, poll_lyrics, store
    from shared.main.lyrics import cached as lyrics_cached
    from shared.music_identity import synced_lyrics_safe

    db = instance_db()
    offset_ms = db.get_lyrics_offset(audio_key(youtube_id))
    vouched = source_kind is None or synced_lyrics_safe(str(source_kind))

    def payload(record, cached=False, enriching=False):
        return _lyrics_payload(
            record,
            cached=cached,
            source_kind=source_kind,
            audio_duration=duration,
            offset_ms=offset_ms,
            enriching=enriching,
        ), 200

    cache_key = metadata_cache_key(artist, title, album, duration)

    def serve_with_enrichment(record, cached=False):
        if not vouched:
            return payload(record, cached=cached, enriching=False)
        updated, enriching = _kick_enrichment(
            db, cache_key if persist else None, artist, title, album, duration, record, persist=persist,
        )
        return payload(updated, cached=cached, enriching=enriching)

    if persist and not refresh:
        cached = lyrics_cached(db, cache_key)
        if cached:
            return serve_with_enrichment(cached, cached=True)

    lookup_status, record = poll_lyrics(artist, title, album, duration)
    if lookup_status != "complete":
        return _lyrics_payload(status="pending"), 202
    if record is None:
        return _lyrics_payload(status="unavailable"), 200
    if persist:
        store(db, cache_key, record)
    return serve_with_enrichment(record, cached=False)


@library_bp.route("/api/v1/lyrics/<ref>", methods=["GET"])
@require_library_read
@rate_limit("lyrics_by_ref", limit=60, window_sec=60)
def lyrics_by_ref(ref: str):
    """The lyrics document for the recording named by a Playable Ref."""
    from shared.identity.hardening import request_account_scopes
    from shared.main.lyrics_formats import display_lyric_lines
    from shared.refs import Ref

    try:
        parsed = Ref.parse(ref)
    except ValueError:
        return jsonify(error="Invalid lyrics reference", code="invalid_ref"), 400

    track, source, video_id, persist = _lyrics_rendition(parsed)
    refresh = request.args.get("refresh") in ("1", "true")
    payload, status = _ref_lyrics(track, source, video_id, persist, refresh=refresh)
    result = jsonify({
        "status": payload["status"],
        "lines": display_lyric_lines(payload["rich_synced"], payload["synced"]),
        "plain": payload["plain"],
        "instrumental": payload["instrumental"],
        "credit": payload["provider"],
        "timing_safe": payload["timing_safe"],
        "synced_duration": payload["synced_duration"],
        "offset_ms": payload["offset_ms"],
        "enriching": payload["enriching"],
        "rich_synced": payload["rich_synced"],
        "timing_editable": bool(track is not None or video_id) and SCOPE_LIBRARY_WRITE in request_account_scopes(),
    })
    result.status_code = status
    result.headers["Cache-Control"] = "private, no-store"
    result.vary.update(("Cookie", "Authorization", "X-Soundsible-Admin-Token"))
    return result


def _lyrics_rendition(ref):
    from shared.api.v1.media import _preview_source
    from shared.collection.items import Collection
    from shared.collection.refs import storage_id_from_ref
    from shared.collection.user_cores import get_item_track
    from shared.media.media_paths import catalog_track_source
    from shared.url_utils import validate_youtube_video_id

    track, source, video_id, persist = None, None, None, False
    if ref.kind in ("file", "item"):
        ident = storage_id_from_ref(ref.kind, ref.id)
        if not ident:
            return None, None, None, False
        api = _get_api()
        lib = api["get_library"]()
        track = api["get_track_by_id"](lib, ident) if ref.kind == "file" else get_item_track(lib, ident)
        if track is None and ref.kind == "item" and lib.db and (video_id := _preview_source(lib, ident)):
            source, persist = Collection(lib.db).item_description(ident)
    elif ref.kind == "catalog_track":
        source = catalog_track_source(ref.id)
        if source:
            video_id = source.get("video_id")
            if video_id is not None and not validate_youtube_video_id(video_id):
                return None, None, None, False

    if track is not None and (track.media_kind == "podcast_episode" or not track.artist or not track.title):
        track = None
    if not source or source.get("media_kind") == "podcast_episode":
        source, video_id = None, None
    return track, source, video_id, persist


def _ref_lyrics(track, source, video_id, persist, *, refresh=False):
    from shared.deezer_catalog import duration_seconds

    if track is not None:
        return _track_lyrics(track, refresh=refresh)
    unavailable = _lyrics_payload(status="unavailable"), 200
    if not source:
        return unavailable
    artist, title = str(source.get("artist") or "").strip(), str(source.get("title") or "").strip()
    if not artist or not title:
        return unavailable
    try:
        duration = duration_seconds(source.get("duration"))
    except OverflowError:
        duration = None
    # A description can find the song's text even when the audio rendition is
    # selected later by Media. It cannot certify timing or name an offset.
    source_kind = source.get("playback_source_kind") if video_id else "unverified"
    return _metadata_lyrics(artist, title, source.get("album"), duration, source_kind, video_id, persist=persist, refresh=refresh)


#: Further than any intro or coda a cut adds; anything beyond is a typo.
_MAX_LYRICS_OFFSET_MS = 10 * 60 * 1000


@library_bp.route("/api/v1/lyrics/<ref>/offset", methods=["PUT"])
@require_scope(SCOPE_LIBRARY_WRITE, allow_trusted_network=True)
@rate_limit("lyrics_offset", limit=60, window_sec=60)
def set_lyrics_offset_by_ref(ref: str):
    from shared.main.lyrics import audio_key
    from shared.refs import Ref

    try:
        parsed = Ref.parse(ref)
    except ValueError:
        return jsonify(error="Invalid lyrics reference", code="invalid_ref"), 400

    data = request.get_json(silent=True)
    if not isinstance(data, dict) or "offset_ms" not in data:
        return jsonify(error="offset_ms is required"), 400
    offset = data["offset_ms"]
    if offset is not None and (type(offset) is not int or abs(offset) > _MAX_LYRICS_OFFSET_MS):
        return jsonify(error="offset_ms must be integer milliseconds within ten minutes, or null"), 400

    track, _, video_id, _ = _lyrics_rendition(parsed)
    key = audio_key(getattr(track, "youtube_id", video_id), track.id if track is not None else None)
    if not key:
        return jsonify(error="No writable lyrics timing for this recording", code="unavailable"), 404
    return _save_lyrics_offset(key, offset)


@library_bp.route("/api/lyrics/offset", methods=["PUT"])
@require_scope(SCOPE_LIBRARY_WRITE, allow_trusted_network=True)
@rate_limit("lyrics_offset", limit=60, window_sec=60)
def set_lyrics_offset():
    """Line a recording's lyrics up by hand: ``offset_ms`` later (or earlier,
    negative) than their timing says. ``null`` forgets the correction.

    Names the audio by ``track_id`` (a library track) or ``youtube_id`` (a
    stream). The offset belongs to that audio for everyone on this engine:
    it is a fact about the recording, not a preference.
    """
    from shared.main.lyrics import audio_key

    data = request.get_json(silent=True) or {}
    raw = data.get("offset_ms")
    if raw is None:
        offset_ms = None
    elif isinstance(raw, bool) or not isinstance(raw, (int, float)) or abs(raw) > _MAX_LYRICS_OFFSET_MS:
        return jsonify({"error": "offset_ms must be milliseconds within ten minutes, or null"}), 400
    else:
        offset_ms = int(round(raw))

    track_id = str(data.get("track_id") or "").strip()
    if track_id:
        api = _get_api()
        lib = api["get_library"]()
        track = api["get_track_by_id"](lib, track_id)
        if not track:
            return jsonify({"error": "Track not found"}), 404
        key = audio_key(getattr(track, "youtube_id", None), track.id)
    else:
        key = audio_key(str(data.get("youtube_id") or "").strip() or None)
    if not key:
        return jsonify({"error": "track_id or a valid youtube_id is required"}), 400

    return _save_lyrics_offset(key, offset_ms)


def _save_lyrics_offset(key, offset_ms):
    from shared.database import instance_db

    instance_db().set_lyrics_offset(key, offset_ms)
    return jsonify({"offset_ms": offset_ms})


def _metadata_target(api, track_id, ref):
    """Resolve the legacy ID or an exact v1 music file in this account."""
    from shared.collection.refs import storage_id_from_ref
    from shared.refs import Ref

    if ref is not None:
        try:
            parsed = Ref.parse(ref)
            track_id = storage_id_from_ref("file", parsed.id) if parsed.kind == "file" else None
        except ValueError:
            track_id = None
        if not track_id:
            return None, None, (jsonify(error="A file reference is required", code="invalid_ref"), 400)
    lib = api["get_library"]()
    track = api["get_track_by_id"](lib, track_id)
    if not track or (ref is not None and track.media_kind not in (None, "music")):
        return None, None, (jsonify(error="Track not found"), 404)
    return lib, track.id, None


def _metadata_result(track_id, ref):
    if ref is not None:
        return jsonify(status="success", ref=ref)
    return jsonify(status="success", storage="library", id=track_id)


@library_bp.route("/api/library/track-labels/<track_id>/metadata", methods=["POST"])
@library_bp.route("/api/v1/library/files/<ref>/metadata", methods=["POST"])
@require_scope(SCOPE_LIBRARY_WRITE, allow_trusted_network=True)
@rate_limit("library_edit_labels", limit=60, window_sec=60)
@serialized
def update_track_labels(track_id=None, ref=None):
    """Edit library labels while keeping audio, storage identity and references."""
    api = _get_api()
    lib, track_id, error = _metadata_target(api, track_id, ref)
    if error is not None:
        return error
    data = request.get_json(silent=True)
    allowed = {"title", "artist", "album", "album_artist"}
    if not isinstance(data, dict) or not data or not set(data) <= allowed:
        return jsonify({"error": "Invalid metadata fields"}), 400
    if any(not (isinstance(value, str) and len(value) <= 4096)
           and not (key == "album_artist" and value is None)
           for key, value in data.items()):
        return jsonify({"error": "Invalid metadata value"}), 400
    if not api["mark_track_metadata_updated"](lib, track_id, changes=data):
        return jsonify({"error": "Track not found"}), 404
    return _metadata_result(track_id, ref)


@library_bp.route("/api/library/track-labels/<track_id>/cover", methods=["POST"])
@library_bp.route("/api/v1/library/files/<ref>/cover", methods=["POST"])
@require_scope(SCOPE_LIBRARY_WRITE, allow_trusted_network=True)
@rate_limit("library_edit_label_cover", limit=30, window_sec=60)
@serialized
def upload_track_label_cover(track_id=None, ref=None):
    """Persist a validated sidecar; never download/rewrite/re-key the audio."""
    from shared.media.artwork import artwork_store, MAX_BYTES
    from PIL import Image, UnidentifiedImageError
    api = _get_api()
    lib, track_id, error = _metadata_target(api, track_id, ref)
    if error is not None:
        return error
    file = request.files.get("file")
    if file is None or not file.filename:
        return jsonify({"error": "Image file required"}), 400
    store = artwork_store()
    data = file.stream.read(MAX_BYTES + 1)
    try:
        digest = store.put(data)
    except (ValueError, UnidentifiedImageError, OSError, Image.DecompressionBombError):
        return jsonify({"error": "Invalid artwork"}), 400
    # Commit account metadata first; a failed save never publishes the new cover.
    if not api["mark_track_metadata_updated"](lib, track_id, cover_source="manual"):
        return jsonify({"error": "Track not found"}), 404
    store.bind_override(track_id, digest, "manual")
    api["emit_to_user"]("library_updated", payload={"cover_changed": True})
    return _metadata_result(track_id, ref)


@library_bp.route("/api/library/track-labels/<track_id>/cover/none", methods=["POST"])
@library_bp.route("/api/v1/library/files/<ref>/cover/none", methods=["POST"])
@require_scope(SCOPE_LIBRARY_WRITE, allow_trusted_network=True)
@rate_limit("library_clear_label_cover", limit=30, window_sec=60)
@serialized
def clear_track_label_cover(track_id=None, ref=None):
    api = _get_api()
    lib, track_id, error = _metadata_target(api, track_id, ref)
    if error is not None:
        return error
    if not api["mark_track_metadata_updated"](lib, track_id, cover_source="none"):
        return jsonify({"error": "Track not found"}), 404
    return _metadata_result(track_id, ref)


@library_bp.route("/api/library/favourites", methods=["GET"])
def get_favourites():
    """Favourite **library** track ids. Stable contract for agents and the car UI.

    Resolved against the library rather than read straight off the stored `lib:`
    keys, so a song favourited as a preview and downloaded later shows up here
    the moment it lands.
    """
    api = _get_api()
    api["get_library"]()
    return jsonify(api["favourite_library_ids"]())


@library_bp.route("/api/library/favourites/entries", methods=["GET"])
def get_favourite_entries():
    """The favourites list — identity keys plus the snapshot needed to render
    and stream a song that is not downloaded. Newest first."""
    api = _get_api()
    api["get_library"]()
    return jsonify(
        {"version": 2, "favourites": api["favourites_manager"].get_favourite_entries()}
    )


@library_bp.route("/api/library/saved", methods=["GET"])
def get_saved_entries():
    """Every song in this account's library that is not (or not only) a file:
    identity keys, snapshot, and whether it is marked a favourite. Newest first.

    Compatibility facade over canonical collection properties. New clients use
    /api/library/collection for items, sources and playlists in one snapshot.
    """
    api = _get_api()
    api["get_library"]()
    return jsonify({"version": 3, "saved": api["favourites_manager"].get_entries()})


@library_bp.route("/api/library/collection", methods=["GET"])
def get_collection():
    """One account snapshot: musical items, sources, marks and memberships (`shared/main/collection/sync.py`)."""
    lib = _get_api()["get_library"]()
    lib.refresh_if_stale()
    token = sync.cursor(lib)
    if request.if_none_match.contains_weak(token):
        response = jsonify(None)
        response.status_code = 304
    else:
        response = jsonify(sync.collection_payload(lib))
    response.set_etag(token, weak=True)
    response.headers['Cache-Control'] = 'private, no-cache'
    response.vary.update(('Cookie', 'X-Soundsible-Admin-Token'))
    return response


@library_bp.route("/api/library/saved/toggle", methods=["POST"])
@require_scope(SCOPE_LIBRARY_WRITE, allow_trusted_network=True)
@rate_limit("library_toggle_saved", limit=120, window_sec=60)
def toggle_saved():
    """Add or remove a song from the library by identity (`entry`), no file involved."""
    _get_api()["get_library"]()
    data = request.json or {}
    entry = data.get("entry") or data.get("saved")
    if not isinstance(entry, dict):
        return jsonify({"error": "entry must be an object"}), 400
    try:
        is_saved = saved_songs.toggle_saved(entry)
    except ValueError as exc:
        return jsonify({"error": str(exc)}), 400
    return jsonify({"status": "success", "is_saved": is_saved})


#: Longer than any record; an artist's catalogue arrives in several of these.
_MAX_SAVED_BATCH = 500


@library_bp.route("/api/library/saved/set", methods=["POST"])
@require_scope(SCOPE_LIBRARY_WRITE, allow_trusted_network=True)
@rate_limit("library_set_saved", limit=30, window_sec=60)
def set_saved():
    """Save many songs, or take them out, by identity — an album in one act.

    Never flips a song: see `FavouritesManager.set_saved` for what removing
    leaves alone.
    """
    _get_api()["get_library"]()
    data = request.json or {}
    entries = data.get("entries")
    saved = data.get("saved")
    if not isinstance(entries, list) or not isinstance(saved, bool):
        return jsonify({"error": "entries must be an array and saved a boolean"}), 400
    if len(entries) > _MAX_SAVED_BATCH:
        return jsonify({"error": f"at most {_MAX_SAVED_BATCH} entries at once"}), 400
    return jsonify({"status": "success", "changed": len(saved_songs.set_saved(entries, saved))})


@library_bp.route("/api/library/favourites", methods=["PUT"])
@require_scope(SCOPE_LIBRARY_WRITE, allow_trusted_network=True)
@rate_limit("library_set_favourite", limit=120, window_sec=60)
def set_favourite():
    """Set a captured intention without toggling another client's updated mark."""
    data = request.get_json(silent=True) or {}
    if not isinstance(data, dict):
        return jsonify(error="object body required"), 400
    entry, marked = data.get("entry"), data.get("marked")
    if not isinstance(entry, dict) or not isinstance(marked, bool):
        return jsonify(error="entry and boolean marked are required"), 400
    _get_api()["get_library"]()
    try:
        result = saved_songs.set_favourite(entry, marked, save_if_missing=False)
    except ValueError as exc:
        return jsonify(error=str(exc)), 400
    return jsonify(is_favourite=result)


@library_bp.route("/api/library/favourites/toggle", methods=["POST"])
@require_scope(SCOPE_LIBRARY_WRITE, allow_trusted_network=True)
@rate_limit("library_toggle_favourite", limit=120, window_sec=60)
def toggle_favourite():
    """Toggle the favourite mark, by identity (`favourite`) or library id (`track_id`).

    Marking a song the library does not hold saves it in the same act — you
    cannot single out a song you do not have. Unmarking leaves it saved.
    """
    api = _get_api()
    api["get_library"]()
    data = request.json or {}
    favourite = data.get("favourite")
    manager = api["favourites_manager"]

    if isinstance(favourite, dict):
        try:
            is_fav = manager.set_favourite(favourite)
        except ValueError as exc:
            return jsonify({"error": str(exc)}), 400
        if is_fav:
            saved_songs.schedule_resolve(favourite)
    else:
        track_id = data.get("track_id")
        if not track_id:
            return jsonify({"error": "No track_id provided"}), 400
        try:
            is_fav = manager.toggle(track_id)
        except ValueError:
            return jsonify({"error": "Track not found"}), 404

    # Other devices on this account would otherwise not see the change until a
    # full library sync — every other mutating route here already emits.
    api["emit_to_user"]("favourites_updated")
    try:
        from shared.discovery_signals import notify_discovery_signal

        notify_discovery_signal(always_refresh=bool(is_fav))
    except Exception:
        logger.debug("Discovery feed notify failed after favourite toggle", exc_info=True)
    return jsonify({"status": "success", "is_favourite": is_fav, "is_fav": is_fav})


@library_bp.route("/api/library/playlists", methods=["POST"])
@require_scope(SCOPE_LIBRARY_WRITE, allow_trusted_network=True)
@rate_limit("playlist_create", limit=60, window_sec=60)
def create_playlist():
    from shared.main.collection import playlists

    try:
        metadata, _ = playlists.create_playlist(request.json or {})
    except playlists.PlaylistError as exc:
        return jsonify(error=str(exc)), exc.status
    return _playlist_mutation_response(metadata)


@library_bp.route("/api/library/playlist-edits", methods=["PATCH"])
@library_bp.route("/api/library/playlists", methods=["PATCH"])
@require_scope(SCOPE_LIBRARY_WRITE, allow_trusted_network=True)
@rate_limit("playlist_reorder", limit=60, window_sec=60)
def reorder_playlists():
    from shared.main.collection import playlists

    try:
        metadata = playlists.reorder_playlists(
            request.json or {}, require_snapshot=request.path.startswith("/api/library/playlist-edits"),
        )
    except playlists.PlaylistError as exc:
        return jsonify(error=str(exc)), exc.status
    return _playlist_mutation_response(metadata)


@library_bp.route("/api/library/playlists/<path:name>/tracks", methods=["POST"])
@require_scope(SCOPE_LIBRARY_WRITE, allow_trusted_network=True)
@rate_limit("playlist_add_track", limit=120, window_sec=60)
def add_track_to_playlist(name):
    from shared.main.collection import playlists

    data = request.json or {}
    if not isinstance(data, dict):
        return jsonify(error="object body required"), 400
    try:
        if "entry" in data:
            lib, item_id, _ = playlists.add_to_playlist(unquote(name), entry=data["entry"])
            return jsonify(status="success", item_id=item_id, **sync.collection_payload(lib))
        _, _, metadata = playlists.add_to_playlist(unquote(name), item_id=data.get("track_id"))
    except playlists.PlaylistError as exc:
        return jsonify(error=str(exc)), exc.status
    return _playlist_mutation_response(metadata)


@library_bp.route("/api/library/playlists/<path:name>/tracks/<track_id>", methods=["DELETE"])
@require_scope(SCOPE_LIBRARY_WRITE, allow_trusted_network=True)
@rate_limit("playlist_remove_track", limit=120, window_sec=60)
@serialized
def remove_track_from_playlist(name, track_id):
    name = unquote(name)
    api = _get_api()
    lib, metadata = api["ensure_library_metadata"]()
    if not metadata:
        return jsonify({"error": "Library not loaded"}), 404
    if name not in metadata.playlists:
        return jsonify({"error": "Playlist not found"}), 404
    metadata = metadata.copy_for_playlist_edit()
    if not metadata.remove_from_playlist(name, track_id):
        return jsonify({"error": "Remove from playlist failed"}), 500
    return _commit_playlists(api, lib, metadata)


@library_bp.route("/api/library/playlist-edits/<path:name>", methods=["PATCH"])
@library_bp.route("/api/library/playlists/<path:name>", methods=["PATCH"])
@require_scope(SCOPE_LIBRARY_WRITE, allow_trusted_network=True)
@rate_limit("playlist_update", limit=80, window_sec=60)
def update_playlist(name):
    from shared.main.collection import playlists

    try:
        metadata = playlists.update_playlist(
            unquote(name), request.json or {},
            require_snapshot=request.path.startswith("/api/library/playlist-edits"),
        )
    except playlists.PlaylistError as exc:
        return jsonify(error=str(exc)), exc.status
    return _playlist_mutation_response(metadata)


@library_bp.route("/api/library/playlist-edits/<path:name>", methods=["DELETE"])
@library_bp.route("/api/library/playlists/<path:name>", methods=["DELETE"])
@require_scope(SCOPE_LIBRARY_WRITE, allow_trusted_network=True)
@rate_limit("playlist_delete", limit=60, window_sec=60)
def delete_playlist(name):
    from shared.main.collection import playlists

    try:
        metadata = playlists.delete_playlist(
            unquote(name), request.get_json(silent=True) or {},
            require_snapshot=request.path.startswith("/api/library/playlist-edits"),
        )
    except playlists.PlaylistError as exc:
        return jsonify(error=str(exc)), exc.status
    return _playlist_mutation_response(metadata)


@library_bp.route("/api/library/repair", methods=["POST"])
@require_scope(SCOPE_LIBRARY_WRITE, allow_trusted_network=True)
@rate_limit("library_repair", limit=6, window_sec=300)
def repair_library_files():
    """Drop video streams and cap artwork on the files this library holds.

    `dry_run` defaults to true: the pass rewrites files and re-keys track ids,
    and both of those are worth reading a report about first. Progress goes to
    the downloader log, which is where the other maintenance passes report.
    """
    from shared.collection.library_tasks import run_library_repair_task

    data = request.json or {}
    dry_run = data.get("dry_run", True)
    try:
        limit = max(0, int(data.get("limit") or 0))
    except (TypeError, ValueError):
        limit = 0
    run_library_repair_task(bool(dry_run), limit)
    return jsonify({"status": "started", "dry_run": bool(dry_run), "limit": limit})


@library_bp.route('/api/library/saved-entities', methods=['GET'])
def get_saved_entities():
    from shared.main.collection.saved_entities import get_entries
    return jsonify({'entities': get_entries()})


@library_bp.route('/api/library/saved-entities', methods=['PUT'])
@require_scope(SCOPE_LIBRARY_WRITE, allow_trusted_network=True)
@rate_limit('library_saved_entities', limit=120, window_sec=60)
def update_saved_entity():
    from shared.main.collection.saved_entities import set_saved
    from shared.presence.realtime import emit_to_user
    data = request.get_json(silent=True)
    if not isinstance(data, dict):
        return jsonify({'error': 'Expected an object'}), 400
    try:
        entries = set_saved(data.get('entry'), data.get('saved'))
    except ValueError as exc:
        return jsonify({'error': str(exc)}), 400
    emit_to_user('saved_entities_updated')
    return jsonify({'entities': entries})
