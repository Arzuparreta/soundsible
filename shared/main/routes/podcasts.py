"""
Podcast subscriptions, RSS episodes, and enclosure preview streaming.
"""

from __future__ import annotations

import logging
import math

import requests
from flask import Blueprint, Response, jsonify, request, send_file, stream_with_context

from shared.api.streaming import iter_audio_chunks
from shared.identity.hardening import SCOPE_LIBRARY_WRITE, rate_limit, require_scope
from shared.main.podcasts.preview_token import decode_enclosure_stream_token, mint_enclosure_stream_token
from shared.main.podcasts import episodes as podcast_episodes, subscriptions as subscriptions_service
from shared.main.podcasts.rss import assert_safe_http_url

logger = logging.getLogger(__name__)

podcasts_bp = Blueprint("podcasts", __name__, url_prefix="")

_ITUNES_SEARCH = "https://itunes.apple.com/search"
@podcasts_bp.route("/api/podcasts/subscriptions", methods=["GET"])
@rate_limit("podcasts_list", limit=60, window_sec=60)
def list_subscriptions():
    from shared.collection.user_cores import ensure_library_metadata

    _, metadata = ensure_library_metadata()
    if not metadata:
        return jsonify({"subscriptions": []})
    return jsonify({"subscriptions": list(metadata.podcast_subscriptions)})


@podcasts_bp.route("/api/podcasts/subscribe", methods=["POST"])
@require_scope(SCOPE_LIBRARY_WRITE, allow_trusted_network=True)
@rate_limit("podcasts_subscribe", limit=40, window_sec=60)
def subscribe():
    data = request.get_json(silent=True) or {}
    try:
        sub = subscriptions_service.subscribe(
            data.get("rss_url") or "", title=data.get("title") or "", author=data.get("author") or "",
            image_url=data.get("image_url") or "", itunes_collection_id=data.get("itunes_collection_id") or "")
    except subscriptions_service.SubscriptionError as exc:
        return jsonify({"error": str(exc)}), exc.status
    return jsonify({"status": "success", "subscription": sub})


@podcasts_bp.route("/api/podcasts/subscriptions/<feed_id>", methods=["DELETE"])
@require_scope(SCOPE_LIBRARY_WRITE, allow_trusted_network=True)
@rate_limit("podcasts_unsub", limit=40, window_sec=60)
def unsubscribe(feed_id: str):
    try:
        subscriptions_service.unsubscribe(feed_id)
    except subscriptions_service.SubscriptionError as exc:
        return jsonify({"error": str(exc)}), exc.status
    return jsonify({"status": "success"})


@podcasts_bp.route("/api/podcasts/feeds/<feed_id>/episodes", methods=["GET"])
@rate_limit("podcasts_episodes", limit=120, window_sec=60)
def feed_episodes(feed_id: str):
    flags = ("1", "true", "yes")
    body, status = podcast_episodes.subscription_episodes(
        feed_id, cached=request.args.get("cached") in flags, refresh=request.args.get("refresh") in flags
    )
    return jsonify(body), status


@podcasts_bp.route("/api/podcasts/episodes-by-url", methods=["GET"])
@rate_limit("podcasts_episodes_browse", limit=120, window_sec=60)
def episodes_by_feed_url():
    rss_url = (request.args.get("rss_url") or "").strip()
    after = max(0, request.args.get("after", 0, type=int))
    body, status = podcast_episodes.feed_by_url(rss_url, after)
    return jsonify(body), status


@podcasts_bp.route("/api/podcasts/artwork", methods=["GET"])
@rate_limit("podcasts_artwork", limit=600, window_sec=60)
def podcast_artwork():
    """Show or episode artwork, fetched by the engine (see
    `shared.main.podcasts.artwork`) and served as a JPEG of at most `size` pixels."""
    return draw_remote_artwork((request.args.get("url") or "").strip())


def draw_remote_artwork(url: str):
    """A remote picture fetched, sized (`?size=`, `?fit=`) and cached by the engine."""
    from shared.main.podcasts import artwork
    from shared.media.artwork import SIZES

    size = request.args.get("size")
    fit = request.args.get("fit", "original")
    try:
        assert_safe_http_url(url)
    except ValueError as e:
        return jsonify({"error": str(e)}), 400
    if size not in (None, *(str(n) for n in SIZES)) or fit not in ("original", "square"):
        return jsonify({"error": "Invalid artwork variant"}), 400
    try:
        variant = artwork.open_artwork(url, int(size) if size else artwork.DEFAULT_SIZE, fit == "square")
    except artwork.Unavailable:
        response = jsonify({"error": "Artwork unavailable"})
        response.status_code = 404
        response.headers["Cache-Control"] = f"private, max-age={artwork.FAILURE_SEC}"
        return response
    except OSError as e:
        logger.warning("Podcast artwork not drawn: %s", e)
        response = jsonify({"error": "Artwork temporarily unavailable"})
        response.status_code = 503
        response.headers["Cache-Control"] = "private, no-store"
        response.headers["Retry-After"] = str(math.ceil(max(2, getattr(e, "seconds", 2))))
        return response
    try:
        # The name says which image and size; the time says which drawing of it,
        # so a cover redrawn after its publisher replaced it is not a 304.
        response = send_file(variant.file, mimetype="image/jpeg", conditional=False,
                             etag=f"{variant.etag}-{int(variant.modified)}", last_modified=variant.modified)
        response.content_length = variant.size
        response.make_conditional(request.environ, accept_ranges=True, complete_length=variant.size)
        response.call_on_close(variant.file.close)
        if response.status_code == 304:
            variant.file.close()
    except BaseException:
        variant.file.close()
        raise
    response.headers["Cache-Control"] = "private, max-age=604800"
    response.headers["Content-Security-Policy"] = "default-src 'none'; sandbox"
    return response


@podcasts_bp.route("/api/podcasts/enclosure/peek", methods=["POST"])
@rate_limit("podcasts_peek", limit=120, window_sec=60)
def enclosure_peek():
    data = request.get_json(silent=True) or {}
    url = (data.get("enclosure_url") or "").strip()
    if not url:
        return jsonify({"error": "enclosure_url required"}), 400
    try:
        assert_safe_http_url(url)
    except ValueError as e:
        return jsonify({"error": str(e)}), 400
    token, exp = mint_enclosure_stream_token(url)
    return jsonify({"stream_token": token, "expires_at": exp})


@podcasts_bp.route("/api/podcasts/stream/<token>", methods=["GET"])
@rate_limit("podcasts_stream", limit=120, window_sec=60)
def enclosure_stream(token: str):
    decoded = decode_enclosure_stream_token(token)
    if not decoded:
        return jsonify({"error": "Invalid or expired token"}), 400
    return stream_enclosure(decoded["enclosure_url"])


def episode_audio(ident: str):
    """`/api/v1/media/episode:<id>`: the enclosure, streamed through the engine."""
    from shared.main.refs import episode_enclosure

    url = episode_enclosure(ident)
    if url is None:
        return jsonify(error="No media for this reference", code="media_not_found"), 404
    return stream_enclosure(url)


def stream_enclosure(url: str):
    """Proxy a podcast enclosure, passing the client's `Range` through."""
    from shared.url_utils import TooManyRedirectsError, safe_http_get

    try:
        assert_safe_http_url(url)
    except ValueError:
        return jsonify({"error": "Invalid URL"}), 400
    range_header = request.headers.get("Range")
    req_headers = {"User-Agent": "SoundsiblePodcast/1.0", "Accept": "audio/*,*/*"}
    if range_header:
        req_headers["Range"] = range_header
    resp = None
    try:
        resp = safe_http_get(url, headers=req_headers, stream=True, timeout=(5, 120), getter=requests.get)
        resp.raise_for_status()

        out_headers = {}
        ct = resp.headers.get("Content-Type")
        if ct:
            out_headers["Content-Type"] = ct
        cr = resp.headers.get("Content-Range")
        if cr:
            out_headers["Content-Range"] = cr
        cl = resp.headers.get("Content-Length")
        if cl:
            out_headers["Content-Length"] = cl

        response = Response(
            stream_with_context(iter_audio_chunks(resp)),
            status=resp.status_code,
            headers=out_headers,
            direct_passthrough=True,
        )
        response.call_on_close(resp.close)
        return response
    except TooManyRedirectsError:
        if resp is not None:
            resp.close()
        return jsonify({"error": "Too many redirects"}), 502
    except ValueError:
        if resp is not None:
            resp.close()
        return jsonify({"error": "Invalid URL"}), 400
    except Exception as e:
        if resp is not None:
            resp.close()
        logger.warning("Podcast enclosure stream error: %s", e)
        return jsonify({"error": "Stream unavailable"}), 502
