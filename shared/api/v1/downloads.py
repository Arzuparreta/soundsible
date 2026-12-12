"""Station download jobs and instance downloader preferences."""

from flask import Blueprint, jsonify, request

from shared.commands import CommandError
from shared.commands.station_downloads import queue_snapshot
from shared.downloader.settings import PREFERENCE_KEYS, apply_settings, downloader_preferences, read_settings
from shared.identity.hardening import (
    DOWNLOADER_CONFIG_SCOPES,
    SCOPE_DOWNLOAD_ADD,
    rate_limit,
    request_has_scopes,
    require_any_scope,
    require_library_read,
)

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


@downloads_v1_bp.get("/api/v1/downloads/preferences")
@require_any_scope(*DOWNLOADER_CONFIG_SCOPES, allow_trusted_network=True)
def get_downloader_preferences():
    return _preferences_response(downloader_preferences(read_settings()))


@downloads_v1_bp.post("/api/v1/downloads/preferences")
@require_any_scope(*DOWNLOADER_CONFIG_SCOPES, allow_trusted_network=True)
@rate_limit("downloader_config_update", limit=20, window_sec=60)
def update_downloader_preferences():
    from shared.downloader.config import DOWNLOAD_QUALITIES

    body = request.get_json(silent=True)
    if not isinstance(body, dict) or not body or body.keys() - PREFERENCE_KEYS.keys():
        return jsonify(error="Expected downloader preference fields", code="invalid_downloader_preferences"), 400
    if "quality" in body and body["quality"] not in DOWNLOAD_QUALITIES:
        return jsonify(error="Invalid download quality", code="invalid_downloader_preferences"), 400
    values = {}
    for key, value in body.items():
        if key != "quality" and not isinstance(value, bool):
            return jsonify(error=f"{key} must be a boolean", code="invalid_downloader_preferences"), 400
        values[PREFERENCE_KEYS[key]] = str(value).lower()
    return _preferences_response(apply_settings(values))


def _preferences_response(preferences):
    response = jsonify(preferences)
    response.headers["Cache-Control"] = "no-store"
    return response
