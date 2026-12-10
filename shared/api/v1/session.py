"""The session channel of contract v1: credentials a signed-in device asks for.

The handshake itself (`GET /api/session`) is outside every major
(`shared/api/routes/session.py`).
"""

from __future__ import annotations

from flask import Blueprint, jsonify

from shared.identity import media_keys
from shared.identity.hardening import get_request_auth_context, rate_limit

session_v1_bp = Blueprint("session_v1", __name__)


@session_v1_bp.route("/api/v1/session/media-key", methods=["POST"])
@rate_limit("media_key", limit=20, window_sec=60)
def media_key():
    """Mint this device's media key, replacing the one it had (`session.MediaKeyResponse`).

    Only a stored credential of an account can have one — a session, a paired
    device, an agent token — because the key lives exactly as long as it does.
    """
    context = get_request_auth_context()
    record = (context or {}).get("record") or {}
    if not context or context.get("source") not in ("session", "auth_token") or not record.get("user_id"):
        return jsonify(error="A media key belongs to a signed-in device", code="device_credential_required"), 403
    return jsonify(key=media_keys.mint(record["id"], record["user_id"]))
