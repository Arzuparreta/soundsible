"""Discovery: settings, listening feedback, saving a discovered song, and the
read-only Deezer proxy browsers need because api.deezer.com sends no CORS.

The rest of discovery lives in siblings that attach to the same blueprint —
`discovery_feed` (the music feed), `auto_mode` (the planner and DJ engine),
and `podcasts_directory` (Apple).
Importing them here is what registers their routes, so `discovery_bp` still
carries the whole surface.
"""

from __future__ import annotations

import logging
import re

import requests
from flask import Response, g, jsonify, request

from shared.main.podcasts.regions import valid_podcast_country
from shared.identity.hardening import (
    SCOPE_LIBRARY_READ, get_request_auth_context, rate_limit, require_library_read, require_scope,
)
from shared.providers import deezer
from shared.main.listening.discovery_feedback import record_feedback, undo_feedback
from shared.main.listening.discovery_intelligence import (
    POSITIVE_LISTENING_EVENTS,
    artist_identity,
    build_music_recommendations,
    emit_discovery_event,
    load_discovery_settings,
    load_recently_saved_tracks,
    reset_discovery_profile,
    save_discovery_settings,
)

from .discovery_bp import discovery_bp
from shared.main.listening.discovery_common import _get_api, _invalidate_personalized_cache

# Re-exported for external consumers that used to import these from discovery.py.
from shared.main.listening.discovery_common import _DEEZER_TRACK_CACHE_TTL_SEC, _DISCOVERY_FEED_CACHE  # noqa: F401  # imported by tests
from shared.main.listening.discovery_feed import (  # noqa: F401  # imported by tests
    _build_discovery_feed_body,
    _build_music_feed,
    _cached_related_feed_candidates,
    _DISCOVERY_FEED_INFLIGHT,
    _DISCOVERY_FEED_LOCK,
    _schedule_discovery_feed_refresh,
)

# DJ engine symbols that used to be in discovery.py's namespace.
from shared.main.listening.dj_engine import cached_analysis, request_analysis  # noqa: F401  # imported by tests

# Imported for their side effect: each attaches its routes to `discovery_bp`.
from . import discovery_feed as _discovery_feed  # noqa: F401,E402
from . import auto_mode as _auto_mode  # noqa: F401,E402
from . import podcasts_directory as _podcasts_directory  # noqa: F401,E402

logger = logging.getLogger(__name__)

_ALLOWED_PATH = re.compile(
    r"^(playlist/\d+|chart|search|track/\d+|artist/\d+/top)$"
)

_MAX_PERSONALIZED_SEEDS = 5


@discovery_bp.route("/api/discovery/settings", methods=["GET"])
@rate_limit("discovery_settings_get", limit=60, window_sec=60)
def discovery_settings_get():
    return jsonify(load_discovery_settings())


@discovery_bp.route("/api/v1/session/discovery-settings", methods=["GET"])
@rate_limit("discovery_settings_get", limit=60, window_sec=60)
@require_library_read
def session_discovery_settings():
    response = jsonify(learning_enabled=load_discovery_settings()["learning_enabled"])
    response.headers["Cache-Control"] = "no-store"
    return response


@discovery_bp.route("/api/v1/session/playback-settings", methods=["GET"])
@rate_limit("playback_settings_v1_get", limit=60, window_sec=60)
@require_library_read
def session_playback_settings():
    settings = load_discovery_settings()
    response = jsonify(
        autoplay_enabled=bool(settings.get("autoplay_enabled", True)),
        volume_leveling=bool(settings.get("volume_leveling", True)),
        dj_mixing=bool(settings.get("dj_mixing", True)),
    )
    response.headers["Cache-Control"] = "no-store"
    return response


@discovery_bp.route("/api/discovery/settings", methods=["PATCH"])
@rate_limit("discovery_settings_patch", limit=30, window_sec=60)
def discovery_settings_patch():
    data = request.get_json(silent=True) or {}
    if "learning_enabled" in data and not isinstance(data.get("learning_enabled"), bool):
        return jsonify({"error": "learning_enabled must be boolean"}), 400
    if "autoplay_enabled" in data and not isinstance(data.get("autoplay_enabled"), bool):
        return jsonify({"error": "autoplay_enabled must be boolean"}), 400
    if "volume_leveling" in data and not isinstance(data.get("volume_leveling"), bool):
        return jsonify({"error": "volume_leveling must be boolean"}), 400
    if "dj_mixing" in data and not isinstance(data.get("dj_mixing"), bool):
        return jsonify({"error": "dj_mixing must be boolean"}), 400
    if "podcast_country" in data and not valid_podcast_country(data["podcast_country"]):
        return jsonify({"error": "Unsupported podcast country"}), 400
    return jsonify(save_discovery_settings(data))


@discovery_bp.route("/api/discovery/profile", methods=["DELETE"])
@rate_limit("discovery_profile_reset", limit=6, window_sec=60)
def discovery_profile_reset():
    reset_discovery_profile()
    return jsonify({"status": "reset"})


@discovery_bp.route("/api/discovery/events", methods=["POST"])
@rate_limit("discovery_events", limit=240, window_sec=60)
def discovery_events_post():
    data = request.get_json(silent=True) or {}
    event = (data.get("event") or "").strip()
    payload = data.get("payload") if isinstance(data.get("payload"), dict) else {}
    if event not in POSITIVE_LISTENING_EVENTS:
        return jsonify({"error": "Unsupported discovery event"}), 400
    recorded = _record_listening_event(event, payload)
    return jsonify({"status": "recorded" if recorded else "disabled", "recorded": recorded})


_PASSIVE_EVENTS = {
    "music_played_30s",
    "music_play_completed",
    "music_play_skipped_early",
    "music_generated_completed",
    "music_generated_skipped_early",
    "podcast_episode_played_30s",
}
_LISTENING_TEXT_FIELDS = {
    "media_type", "title", "artist", "album", "source", "track_id", "play_session_id",
    "youtube_id", "deezer_id", "deezer_artist_id", "isrc", "mbid",
    "podcast_feed_id", "podcast_episode_id", "podcast_show_title",
}
_LISTENING_NUMBER_FIELDS = {"listened_sec": 0, "duration_sec": 1}


@discovery_bp.route("/api/v1/session/listening-events", methods=["POST"])
@require_scope(SCOPE_LIBRARY_READ)
@rate_limit("discovery_events", limit=240, window_sec=60)
def session_listening_event():
    data = request.get_json(silent=True)
    if not isinstance(data, dict) or set(data) != {"account_id", "event", "payload"}:
        return jsonify(error="Invalid listening event"), 400
    account_id = (get_request_auth_context() or {}).get("user_id")
    if not account_id or data["account_id"] != account_id or g.get("request_user_id") != account_id:
        return jsonify(error="Listening event account does not match the session"), 403

    event, payload = data["event"], data["payload"]
    if (not isinstance(event, str) or event not in _PASSIVE_EVENTS | {"music_search_played"}
            or not isinstance(payload, dict) or not _valid_listening_payload(event, payload)):
        return jsonify(error="Invalid listening event"), 400
    return jsonify(recorded=_record_listening_event(event, payload))


def _valid_listening_payload(event: str, payload: dict) -> bool:
    for key, value in payload.items():
        if key in _LISTENING_TEXT_FIELDS:
            if not isinstance(value, str) or len(value) > 2048:
                return False
        elif key in _LISTENING_NUMBER_FIELDS:
            if type(value) is not int or not _LISTENING_NUMBER_FIELDS[key] <= value <= 2**31 - 1:
                return False
        else:
            return False
    podcast = event == "podcast_episode_played_30s"
    if payload.get("media_type") != ("podcast_episode" if podcast else "music_track"):
        return False
    if not payload.get("title", "").strip() or not payload.get("source", "").strip() or "artist" not in payload:
        return False
    if not podcast and any(key.startswith("podcast_") for key in payload):
        return False
    if event == "music_search_played":
        return payload["source"] == "search" and bool(payload["artist"].strip())
    return bool(payload.get("play_session_id")) and "listened_sec" in payload


def _record_listening_event(event: str, payload: dict) -> bool:
    recorded = emit_discovery_event(event, payload)
    if recorded:
        try:
            from shared.main.listening.discovery_feed import notify_discovery_signal

            notify_discovery_signal(always_refresh=False)
        except Exception:
            _invalidate_personalized_cache()
    return recorded


@discovery_bp.route("/api/discovery/feedback", methods=["POST"])
@rate_limit("discovery_feedback", limit=120, window_sec=60)
def discovery_feedback_post():
    data = request.get_json(silent=True) or {}
    feedback = data.get("feedback")
    if feedback not in ("not_interested", "less_from_artist"):
        return jsonify({"error": "Unsupported feedback"}), 400
    item = data.get("item") if isinstance(data.get("item"), dict) else {}
    if feedback == "less_from_artist" and not artist_identity(item)[0]:
        return jsonify({"error": "artist is required"}), 400
    event_id = record_feedback(feedback, item)
    return jsonify({
        "status": "recorded" if event_id else "disabled",
        "recorded": bool(event_id),
        "event_id": event_id or None,
    })


@discovery_bp.route("/api/discovery/feedback/<event_id>", methods=["DELETE"])
@rate_limit("discovery_feedback_undo", limit=120, window_sec=60)
def discovery_feedback_undo(event_id: str):
    undone = undo_feedback(event_id)
    return jsonify({"status": "undone" if undone else "not_found", "undone": undone}), (200 if undone else 404)


@discovery_bp.route("/api/discovery/save", methods=["POST"])
@rate_limit("discovery_save", limit=60, window_sec=60)
def discovery_save():
    """
    Resolve a Deezer track to YouTube and queue it for download.

    Request body:
      artist       str  required
      title        str  required
      duration     int  optional  seconds
      deezer_id    str  optional  numeric Deezer track id
      cover        str  optional  cover art URL
      confirm_video_id  str  optional  user-confirmed YouTube video id (skips search)

    Response:
      {status: "queued",       confidence, confidence_level, queue_id}
      {status: "needs_review", confidence, confidence_level, candidates: [...]}
      {status: "failed",       reason, candidates: [...]}
    """
    from shared.catalog_resolution import resolve_candidates
    from shared.resolution_confidence import classify_confidence

    data = request.get_json(silent=True) or {}
    artist = (data.get("artist") or "").strip()
    title = (data.get("title") or "").strip()
    if not artist or not title:
        return jsonify({"error": "artist and title are required"}), 400

    duration_s = None
    raw_dur = data.get("duration")
    if raw_dur is not None:
        try:
            duration_s = int(raw_dur)
        except (TypeError, ValueError):
            pass

    deezer_id = (data.get("deezer_id") or "").strip() or None
    cover = (data.get("cover") or "").strip() or None
    confirm_video_id = (data.get("confirm_video_id") or "").strip() or None

    api = _get_api()

    # — User-confirmed video id bypasses search/scoring —
    if confirm_video_id:
        return _queue_confirmed(
            artist, title, duration_s, deezer_id, cover, confirm_video_id, api
        )

    try:
        best, ranked = resolve_candidates(
            api["get_downloader"], artist, title, duration_s,
            external_ids={"deezer_id": deezer_id} if deezer_id else None,
            warm_preview=False, recording_ambiguous=data.get("recording_ambiguous") is True,
        )
    except Exception as exc:
        logger.warning("discovery/save: YouTube search failed: %s", exc)
        return jsonify({"status": "failed", "reason": "search_error", "candidates": []}), 502

    if not best:
        return jsonify({"status": "failed", "reason": "not_found", "candidates": []}), 404
    score = float(best.get("confidence") or 0)
    reason = best.get("confidence_reason") or "no_match"
    level = classify_confidence(score)

    if level == "high":
        return _queue_confirmed(
            artist, title, duration_s, deezer_id, cover, best["id"], api,
            confidence=score, confidence_reason=reason,
        )

    return jsonify({
        "status": "needs_review",
        "confidence": score,
        "confidence_level": level,
        "best": _candidate_summary({**best, "confidence": score, "confidence_reason": reason}),
        "candidates": ranked,
    })


def _candidate_summary(c: dict) -> dict:
    vid = c.get("id") or c.get("youtube_id") or ""
    return {
        "video_id": vid,
        "title": c.get("title") or "",
        "channel": c.get("channel") or c.get("uploader") or "",
        "duration": c.get("duration") or 0,
        "thumbnail": c.get("thumbnail") or (f"https://img.youtube.com/vi/{vid}/mqdefault.jpg" if vid else ""),
        "confidence": c.get("confidence"),
        "confidence_level": c.get("confidence_level") or c.get("confidence_reason"),
    }


def _queue_confirmed(
    artist: str,
    title: str,
    duration_s,
    deezer_id,
    cover,
    video_id: str,
    api: dict,
    confidence: float = 1.0,
    confidence_reason: str = "confirmed",
):
    """Add a confirmed video id to the download queue and return queued status."""
    thumb = cover or (f"https://img.youtube.com/vi/{video_id}/mqdefault.jpg" if video_id else "")
    item = {
        "source_type": "youtube_url",
        "song_str": f"https://www.youtube.com/watch?v={video_id}" if video_id else "",
        "video_id": video_id,
        "display_title": title,
        "display_artist": artist,
        "thumbnail_url": thumb,
        "duration_sec": duration_s,
        "metadata_evidence": {
            "title": title,
            "artist": artist,
            "deezer_id": deezer_id,
            "save_flow": "discovery_save",
        },
    }
    parsed, err = api["parse_intake_item"](item)
    if err:
        return jsonify({"status": "failed", "reason": err, "candidates": []}), 400

    parsed["intake_source"] = parsed.get("source_type")
    import hashlib
    import json as _json
    parsed["intake_payload_hash"] = hashlib.sha256(
        _json.dumps(parsed, sort_keys=True, default=str).encode()
    ).hexdigest()

    new_item = api["queue_manager_dl"].add(parsed, user_id=api["user_id"])
    try:
        if not api["queue_manager_dl"].is_processing:
            api["start_downloader_pump"]()
    except Exception:
        pass

    emit_discovery_event("music_saved_to_library", {
        "artist": artist,
        "title": title,
        "deezer_id": deezer_id,
        "video_id": video_id,
        "confidence": confidence,
    })

    return jsonify({
        "status": "queued",
        "queue_id": new_item.get("id"),
        "video_id": video_id,
        "confidence": confidence,
        "confidence_level": "confirmed" if confidence_reason == "confirmed" else (
            "high" if confidence >= 0.75 else "medium"
        ),
        "confidence_reason": confidence_reason,
    })


@discovery_bp.route("/api/discovery/music/recommendations", methods=["GET"])
@rate_limit("discovery_music_recommendations", limit=120, window_sec=60)
def discovery_music_recommendations():
    limit = min(50, max(1, request.args.get("limit", type=int) or 24))
    api = _get_api()
    lib = api["get_library"]()
    try:
        lib.refresh_if_stale()
    except Exception:
        pass
    metadata = getattr(lib, "metadata", None)
    fav_ids = api["favourite_library_ids"]()
    return jsonify(build_music_recommendations(metadata, fav_ids, limit=limit))


@discovery_bp.route("/api/discovery/music/recently-saved", methods=["GET"])
@rate_limit("discovery_recently_saved", limit=60, window_sec=60)
def discovery_recently_saved():
    limit = min(24, max(1, request.args.get("limit", type=int) or 12))
    api = _get_api()
    lib = api["get_library"]()
    try:
        lib.refresh_if_stale()
    except Exception:
        pass
    metadata = getattr(lib, "metadata", None)
    library_tracks = list(metadata.tracks if metadata and metadata.tracks else [])
    track_by_id = {t.id: t for t in library_tracks}

    saved = load_recently_saved_tracks(limit)
    items = []
    for ev in saved:
        track = track_by_id.get(ev["track_id"])
        item = {
            "track_id": ev["track_id"],
            "title": ev["title"] or (track.title if track else ""),
            "artist": ev["artist"] or (track.artist if track else ""),
            "saved_at": ev["saved_at"],
            "in_library": track is not None,
            "deezer_id": ev["deezer_id"],
            "youtube_id": ev["youtube_id"],
        }
        if track:
            item["cover"] = getattr(track, "cover_art_key", None) or ""
            item["album"] = track.album or ""
            item["duration"] = int(track.duration or 0)
        items.append(item)
    return jsonify({"items": items})


@discovery_bp.route("/api/discovery/deezer/<path:deezer_path>", methods=["GET"])
@rate_limit("discovery_deezer", limit=120, window_sec=60)
def deezer_proxy(deezer_path: str):
    if not _ALLOWED_PATH.fullmatch(deezer_path):
        return jsonify({"error": "Unsupported Deezer path"}), 400
    try:
        resp = deezer.proxy(deezer_path, request.args)
    except requests.RequestException as exc:
        logger.warning("Deezer proxy request failed: %s", exc)
        return jsonify({"error": "Deezer unreachable"}), 502

    ct = resp.headers.get("Content-Type", "application/json")
    return Response(resp.content, status=resp.status_code, content_type=ct)
