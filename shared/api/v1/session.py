"""The session channel of contract v1: credentials a signed-in device asks for.

The handshake itself (`GET /api/session`) is outside every major
(`shared/api/routes/session.py`).
"""

from __future__ import annotations

from flask import Blueprint, jsonify, make_response, request

from shared.database import instance_db
from shared.identity import media_keys, paired_devices
from shared.identity.hardening import (
    current_user_id_from_request,
    get_request_auth_context,
    rate_limit,
)
from shared.identity.user_context import current_user_id
from shared.identity.users import (
    SESSION_COOKIE_NAME,
    UserError,
    authenticate,
    create_session,
    get_user,
    instance_requires_login,
    redeem_invite,
    revoke_session_token,
    revoke_user_sessions,
    set_password,
    sole_passwordless_user,
    verify_password,
)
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


def _clean_device_meta(data: dict) -> tuple[str | None, str]:
    raw_name = str(data.get("device_name") or "").strip()
    device_name = raw_name[:128] if raw_name else None
    raw_type = str(data.get("device_type") or "").strip().lower()
    device_type = raw_type[:32] if raw_type else "ios"
    return device_name, device_type


def _auth_payload(token: str, record: dict, user: dict) -> dict:
    return {
        "token": token,
        "token_id": record["id"],
        "user": user,
        "requires_login": instance_requires_login(),
    }


@session_v1_bp.route("/api/v1/session/login", methods=["POST"])
@rate_limit("session_v1_login", limit=10, window_sec=60)
def login_v1():
    """Authenticate an account and return a revocable Bearer session token."""
    data = request.get_json(silent=True) or {}
    if not isinstance(data, dict):
        return jsonify(error="Expected an object", code="invalid_login"), 400
    username = str(data.get("username") or "").strip()
    password = str(data.get("password") or "")
    device_name, device_type = _clean_device_meta(data)

    if not username:
        user = sole_passwordless_user()
        if not user:
            return jsonify(error="Username is required", code="username_required"), 400
    else:
        user = authenticate(username, password)
        if not user:
            return jsonify(error="Wrong username or password", code="invalid_credentials"), 401

    token, record = create_session(user["id"], device_name=device_name, device_type=device_type)
    return jsonify(_auth_payload(token, record, user)), 200, {"Cache-Control": "no-store"}


@session_v1_bp.route("/api/v1/session/invite-accept", methods=["POST"])
@rate_limit("session_v1_invite_accept", limit=10, window_sec=60)
def invite_accept_v1():
    """Redeem an invitation token and return a revocable Bearer session token."""
    data = request.get_json(silent=True) or {}
    if not isinstance(data, dict):
        return jsonify(error="Expected an object", code="invalid_invite"), 400
    invite_token = str(data.get("token") or "").strip()
    if not invite_token:
        return jsonify(error="Invitation token is required", code="invalid_invite"), 400
    device_name, device_type = _clean_device_meta(data)
    try:
        user = redeem_invite(
            invite_token,
            username=str(data.get("username") or ""),
            password=str(data.get("password") or ""),
        )
    except UserError as exc:
        return jsonify(error=str(exc), code="invalid_invite"), 400
    token, record = create_session(user["id"], device_name=device_name, device_type=device_type)
    return jsonify(_auth_payload(token, record, user)), 201, {"Cache-Control": "no-store"}


@session_v1_bp.route("/api/v1/session/password", methods=["POST"])
@rate_limit("session_v1_password", limit=10, window_sec=60)
def change_password_v1():
    """Change the signed-in account's password and mint a replacement Bearer token."""
    user_id = current_user_id_from_request()
    if not user_id:
        return jsonify(error="Not authenticated", code="unauthorized"), 401
    data = request.get_json(silent=True) or {}
    if not isinstance(data, dict):
        return jsonify(error="Expected an object", code="invalid_password"), 400
    me = get_user(user_id)
    if not me:
        return jsonify(error="Account not found", code="not_found"), 404
    if me["has_password"] and not verify_password(user_id, str(data.get("current_password") or "")):
        return jsonify(error="Current password is wrong", code="wrong_password"), 403
    try:
        set_password(user_id, str(data.get("new_password") or ""), revoke_sessions=False)
    except UserError as exc:
        return jsonify(error=str(exc), code="invalid_password"), 400

    revoke_user_sessions(user_id)
    device_name, device_type = _clean_device_meta(data)
    token, record = create_session(user_id, device_name=device_name, device_type=device_type)
    return jsonify(_auth_payload(token, record, get_user(user_id))), 200, {"Cache-Control": "no-store"}


@session_v1_bp.route("/api/v1/session/logout", methods=["POST"])
@rate_limit("session_v1_logout", limit=30, window_sec=60)
def logout_v1():
    """Revoke the caller's Bearer token or browser session cookie."""
    context = get_request_auth_context(allow_trusted_network=False) or {}
    record = context.get("record") or {}
    if context.get("source") in ("session", "auth_token") and record.get("id"):
        instance_db().revoke_auth_token(record["id"])
    cookie_token = (request.cookies.get(SESSION_COOKIE_NAME) or "").strip()
    if cookie_token:
        revoke_session_token(cookie_token)
    response = make_response(jsonify(status="ok"))
    response.delete_cookie(SESSION_COOKIE_NAME, path="/")
    response.headers["Cache-Control"] = "no-store"
    return response
