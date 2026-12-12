"""Legacy HTTP adapters for the public Apple podcast directory."""

from __future__ import annotations

import logging

from flask import jsonify, request

from shared.identity.hardening import rate_limit, require_library_read
from shared.main.listening.discovery_common import _get_api
from shared.main.listening.discovery_intelligence import build_podcast_recommendations
from shared.main.podcasts import directory
from shared.main.podcasts.regions import PODCAST_COUNTRIES

from .discovery_bp import discovery_bp

logger = logging.getLogger(__name__)


def _request_country() -> str:
    return directory.country_for(request.args.get("country"))


def _directory_error():
    return jsonify({"error": "Directory unreachable", "results": []}), 502


@discovery_bp.route("/api/discovery/podcasts/recommendations", methods=["GET"])
@rate_limit("discovery_podcast_recommendations", limit=120, window_sec=60)
def discovery_podcast_recommendations():
    limit = min(50, max(1, request.args.get("limit", type=int) or 24))
    api = _get_api()
    lib = api["get_library"]()
    try:
        lib.refresh_if_stale()
    except Exception:
        pass
    metadata = getattr(lib, "metadata", None)
    try:
        exploration = directory.exploration(_request_country(), limit, "explicit")
    except Exception as exc:
        logger.info("Podcast recommendation exploration unavailable: %s", exc)
        exploration = []
    return jsonify(build_podcast_recommendations(
        metadata,
        limit=limit,
        exploration_rows=exploration,
    ))


@discovery_bp.route("/api/discovery/podcasts/search", methods=["GET"])
@rate_limit("discovery_podcasts", limit=120, window_sec=60)
def itunes_podcast_search():
    q = (request.args.get("q") or "").strip()
    if not q:
        return jsonify({"results": []})
    limit = min(25, max(1, request.args.get("limit", type=int) or 15))
    try:
        return jsonify({"results": directory.search(q, _request_country(), limit)})
    except directory.DirectoryUnavailable:
        return _directory_error()


@discovery_bp.route("/api/discovery/podcasts/countries", methods=["GET"])
def podcast_countries():
    return jsonify({"countries": sorted(PODCAST_COUNTRIES)})


@discovery_bp.route("/api/v1/session/podcast-country", methods=["GET"])
@rate_limit("podcast_country_settings", limit=60, window_sec=60)
@require_library_read
def session_podcast_country():
    response = jsonify(country=directory.country_for(None), countries=sorted(PODCAST_COUNTRIES))
    response.headers["Cache-Control"] = "no-store"
    return response


def _explicit_segment_from_request() -> str:
    v = (request.args.get("explicit") or "1").strip().lower()
    if v in ("0", "false", "no", "non-explicit", "clean"):
        return "non-explicit"
    return "explicit"


@discovery_bp.route("/api/discovery/podcasts/top", methods=["GET"])
@rate_limit("discovery_podcasts_top", limit=60, window_sec=60)
def itunes_podcast_top():
    country = _request_country()
    limit = min(50, max(1, request.args.get("limit", type=int) or 24))
    try:
        results = directory.top_shows(country, limit, _explicit_segment_from_request())
        return jsonify({"country": country, "results": results})
    except directory.DirectoryUnavailable:
        return _directory_error()


@discovery_bp.route("/api/discovery/podcasts/top-episodes", methods=["GET"])
@rate_limit("discovery_podcast_episodes", limit=60, window_sec=60)
def top_podcast_episodes():
    country = _request_country()
    limit = min(50, max(1, request.args.get("limit", type=int) or 20))
    try:
        return jsonify({"country": country, "results": directory.top_episodes(country, limit)})
    except directory.DirectoryUnavailable:
        return _directory_error()


@discovery_bp.route("/api/discovery/podcasts/episode", methods=["GET"])
@rate_limit("discovery_podcast_episode", limit=60, window_sec=60)
def podcast_chart_episode():
    try:
        result = directory.lookup_episode(
            _request_country(), request.args.get("show_id") or "", request.args.get("episode_id") or ""
        )
    except ValueError:
        return jsonify({"error": "Invalid podcast episode"}), 400
    except directory.DirectoryUnavailable:
        return jsonify({"error": "Directory unreachable"}), 502
    if result is None:
        return jsonify({"error": "Episode unavailable"}), 404
    return jsonify(result)
