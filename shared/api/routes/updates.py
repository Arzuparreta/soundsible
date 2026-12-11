"""The newest Soundsible release, and installing it from the player."""

from flask import Blueprint, jsonify

from shared import updates
from shared.identity.hardening import SCOPE_LIBRARY_READ, rate_limit, require_instance_admin, require_scope

updates_bp = Blueprint("updates", __name__)


@updates_bp.route("/api/updates", methods=["GET"])
@require_scope(SCOPE_LIBRARY_READ, allow_trusted_network=True)
@rate_limit("updates_status", limit=60, window_sec=60)
def get_updates():
    """Any signed-in client may ask: the apps compare their own version with `latest`."""
    return jsonify(updates.status())


@updates_bp.route("/api/updates/check", methods=["POST"])
@require_scope(SCOPE_LIBRARY_READ, allow_trusted_network=True)
@rate_limit("updates_check", limit=10, window_sec=60)
def check_updates():
    """Ask GitHub now. Answers like `GET /api/updates`, with `checking` set until GitHub replies."""
    return jsonify(updates.check_now())


@updates_bp.route("/api/updates/apply", methods=["POST"])
@require_instance_admin(allow_trusted_network=False)
@rate_limit("updates_apply", limit=5, window_sec=300)
def apply_update():
    """Install the newest release and restart. Takes no parameters: the engine picks the release."""
    try:
        version = updates.request_update()
    except updates.UpdateRefused as refused:
        return jsonify({"error": str(refused), "code": refused.code}), 409
    from shared.api import stop_server_soon

    stop_server_soon()
    return jsonify({"status": "restarting", "version": version}), 202
