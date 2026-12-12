"""The account's current station download jobs."""

from flask import Blueprint, jsonify

from shared.acquisition.station_downloads import queue_snapshot
from shared.commands import CommandError
from shared.identity.hardening import SCOPE_DOWNLOAD_ADD, rate_limit, request_has_scopes, require_library_read

downloads_v1_bp = Blueprint("downloads_v1", __name__)


@downloads_v1_bp.get("/api/v1/downloads/queue")
@require_library_read
@rate_limit("download_queue_v1", limit=60, window_sec=60)
def download_queue():
    try:
        body = queue_snapshot(can_manage=request_has_scopes(SCOPE_DOWNLOAD_ADD, allow_trusted_network=True))
    except CommandError as exc:
        body = {"error": str(exc), "code": exc.code}
        status = exc.status
    else:
        status = 200
    response = jsonify(body)
    response.headers["Cache-Control"] = "no-store"
    return response, status
