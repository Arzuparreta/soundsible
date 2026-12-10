"""The sync channel of contract v1: the account's collection in one document (`sync.SyncDocument`).

`GET /api/v1/sync` answers the whole document with its `cursor`; sent back as
`?cursor=` or `If-None-Match`, an unchanged collection answers 304 with no
body. The document is gzipped for a client that accepts it: it is the largest
answer the engine gives (5.6 MB for 3,000 songs, 0.36 MB gzipped), and only
sent when something changed. This module only translates HTTP: the installed
product builds the document (`shared.product_hooks.register_sync`).
"""

from __future__ import annotations

import gzip

from flask import Blueprint, jsonify, request

from shared import product_hooks
from shared.identity.hardening import SCOPE_LIBRARY_READ, rate_limit, require_scope

sync_bp = Blueprint("sync_v1", __name__)


def _private(response, cursor: str):
    response.set_etag(cursor, weak=True)
    # The document is the account's own; a shared cache must never hold it.
    response.headers["Cache-Control"] = "private, no-cache"
    response.vary.update(("Cookie", "Authorization", "X-Soundsible-Admin-Token"))
    return response


@sync_bp.route("/api/v1/sync", methods=["GET"])
@require_scope(SCOPE_LIBRARY_READ, allow_trusted_network=True)
@rate_limit("sync", limit=120, window_sec=60)
def sync():
    source = product_hooks.sync_source()
    if source is None:
        return jsonify(error="No product keeps a collection here", code="sync_unavailable"), 404
    name, build = source
    cursor = name()
    if request.args.get("cursor") == cursor or request.if_none_match.contains_weak(cursor):
        response = jsonify(None)
        response.status_code = 304
        return _private(response, cursor)
    response = jsonify(build(cursor))
    response.vary.add("Accept-Encoding")
    if "gzip" in request.accept_encodings:
        response.set_data(gzip.compress(response.get_data(), 6))
        response.headers["Content-Encoding"] = "gzip"
    return _private(response, cursor)
