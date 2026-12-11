"""The pages channel of contract v1: content screens the engine composes (`pages.Page`).

Named routes serve Home, Discover, New Releases, Search and Podcasts.
`GET /api/v1/pages/<ref>` serves a page about a single entity. This module only translates HTTP: which builders
exist is decided by the installed products (`shared.pages`).
"""

from __future__ import annotations

from flask import Blueprint, jsonify, request

from shared import pages
from shared.identity.hardening import rate_limit, require_library_read
from shared.refs import Ref

pages_bp = Blueprint("pages_v1", __name__)


def _answer(build):
    try:
        body = build()
    except pages.PageUnavailable as exc:
        return jsonify(error=str(exc), code="page_unavailable"), exc.status
    response = jsonify(body)
    # Pages hold the account's own references (what it holds, what it follows).
    response.headers["Cache-Control"] = "private, no-cache"
    response.vary.update(("Cookie", "Authorization", "X-Soundsible-Admin-Token"))
    return response


@pages_bp.route("/api/v1/pages/home", methods=["GET"])
@require_library_read
@rate_limit("pages_home", limit=120, window_sec=60)
def home():
    return _answer(lambda: pages.build_named("home", request.args))


@pages_bp.route("/api/v1/pages/discover", methods=["GET"])
@require_library_read
@rate_limit("pages_discover", limit=120, window_sec=60)
def discover():
    return _answer(lambda: pages.build_named("discover", request.args))


@pages_bp.route("/api/v1/pages/new_releases", methods=["GET"])
@require_library_read
@rate_limit("pages_new_releases", limit=120, window_sec=60)
def new_releases():
    return _answer(lambda: pages.build_named("new_releases", request.args))


@pages_bp.route("/api/v1/pages/search", methods=["GET"])
@require_library_read
@rate_limit("pages_search", limit=120, window_sec=60)
def search():
    return _answer(lambda: pages.build_named("search", request.args))


@pages_bp.route("/api/v1/pages/podcasts", methods=["GET"])
@require_library_read
@rate_limit("pages_podcasts", limit=60, window_sec=60)
def podcasts():
    return _answer(lambda: pages.build_named("podcasts", request.args))


@pages_bp.route("/api/v1/pages/<ref>", methods=["GET"])
@require_library_read
@rate_limit("pages_ref", limit=60, window_sec=60)
def about(ref: str):
    if ref in {"catalog_artist", "catalog_album", "show"}:
        return _answer(lambda: pages.build_named(ref, request.args))
    try:
        parsed = Ref.parse(ref)
    except ValueError:
        return jsonify(error="Not a reference", code="page_unavailable"), 404
    return _answer(lambda: pages.build(parsed, request.args))
