"""HTTP reads for the music discovery feed and Home releases."""

import logging
import time

from flask import jsonify, request

from shared.identity.hardening import rate_limit
from shared.main.listening import discovery_feed

from .discovery_bp import discovery_bp

logger = logging.getLogger(__name__)


@discovery_bp.route("/api/discovery/music/new-releases", methods=["GET"])
@rate_limit("discovery_music_new_releases", limit=120, window_sec=60)
def discovery_music_new_releases():
    """Home New Releases rail from the listener's taste profile."""
    limit = min(24, max(4, request.args.get("limit", type=int) or 12))
    try:
        return jsonify(discovery_feed.build_home_new_releases(limit=limit, refresh=request.args.get("refresh") == "1"))
    except Exception as exc:
        logger.warning("Home new releases failed: %s", exc)
        return jsonify({"generated_at": int(time.time()), "items": [], "revalidating": False})


@discovery_bp.route("/api/discovery/music/feed", methods=["GET"])
@rate_limit("discovery_music_feed", limit=120, window_sec=60)
def discovery_music_feed():
    """Ranked zero-query discovery with stale-while-revalidate delivery."""
    limit = min(16, max(4, request.args.get("limit", type=int) or 10))
    body, status = discovery_feed.read_feed(limit, refresh_requested=request.args.get("refresh") == "1")
    return jsonify(body), status
