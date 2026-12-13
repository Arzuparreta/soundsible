"""The session channel of contract v1: credentials a signed-in device asks for.

The handshake itself (`GET /api/session`) is outside every major
(`shared/api/routes/session.py`).
"""

from __future__ import annotations

from flask import Blueprint, jsonify

from shared.identity import media_keys, paired_devices
from shared.identity.hardening import get_request_auth_context, rate_limit
from shared.identity.user_context import current_user_id
from shared.refs import Ref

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


@session_v1_bp.route("/api/v1/session/paired-devices", methods=["GET"])
@rate_limit("paired_devices_v1_list", limit=60, window_sec=60)
def list_paired_devices():
    context = get_request_auth_context() or {}
    user_id = current_user_id()
    if not paired_devices.can_manage(context, user_id):
        return jsonify(error="Account device credential required", code="device_credential_required"), 403
    credential_id = context["record"]["id"]
    return jsonify(devices=[
        {
            "ref": str(Ref("paired_device", record["id"])),
            "name": record["name"],
            "device_type": record["device_type"],
            "last_used_at": record["last_used_at"],
            "is_current": record["id"] == credential_id,
        }
        for record in paired_devices.list_devices(user_id)
    ]), 200, {"Cache-Control": "no-store"}
