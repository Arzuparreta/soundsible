"""The session handshake (`GET /api/session`), read by every client when it connects.

It sits outside every contract major so that an app of any age can reach it,
and it only ever grows. Shape: `session.SessionResponse` in
`shared/contracts/api/session.schema.json`.
"""

from __future__ import annotations

from flask import Blueprint, g, jsonify, request

from shared import capabilities, components, contract_versions
from shared.identity import paired_devices
from shared.identity.hardening import get_request_auth_context, rate_limit, request_account_scopes
from shared.identity.users import get_user, instance_requires_login
from shared.version import resolve_version

session_bp = Blueprint("session", __name__)


@session_bp.route("/api/session", methods=["GET"])
@rate_limit("session", limit=120, window_sec=60)
def session():
    # An unreadable header is refused before any route runs (`check_contract_header`).
    major = contract_versions.requested_major(request.headers.get(contract_versions.HEADER))
    user_id = g.get("request_user_id")
    user = get_user(user_id) if user_id else None
    scopes = request_account_scopes() if user else set()
    account = None
    if user:
        account = {
            "id": user["id"],
            "username": user["username"],
            "display_name": user["display_name"],
            "role": user["role"],
            "scopes": sorted(scopes),
        }
    offered = capabilities.allowed(capabilities.offered(), scopes)
    context = get_request_auth_context()
    for restricted in ("listening_events", "scrobbling", "subsonic_access"):
        if restricted in offered and not context:
            offered.remove(restricted)
    if "paired_device_management" in offered and not paired_devices.can_manage(context, user_id):
        offered.remove("paired_device_management")
    return jsonify({
        "engine_version": resolve_version(),
        "contract": {
            "current": contract_versions.CURRENT_MAJOR,
            "served": list(contract_versions.SERVED_MAJORS),
            "client": major,
            "verdict": contract_versions.verdict(major),
        },
        "requires_login": instance_requires_login(),
        "account": account,
        "products": [
            {"id": spec.id, "name": spec.name}
            for spec in components.enabled_specs() if spec.id != components.BASE_COMPONENT
        ] if user else [],
        "capabilities": offered,
    })


def check_contract_header():
    """Refuse a request that declares a major this engine does not serve.

    The app learns the same from the handshake, which always answers; any
    other route gives it the verdict instead of an answer it cannot read.
    """
    if not request.path.startswith("/api/"):
        return None
    major = contract_versions.requested_major(request.headers.get(contract_versions.HEADER), request.path)
    if major is None:
        return jsonify(error=f"{contract_versions.HEADER} must be a contract major",
                       code="contract_invalid"), 400
    if request.path.rstrip("/") == "/api/session":
        return None
    path_major = contract_versions.path_major(request.path)
    if major in contract_versions.SERVED_MAJORS and path_major is not None and major != path_major:
        return jsonify(error="The contract header and path disagree", code="contract_mismatch"), 400
    if major in contract_versions.SERVED_MAJORS:
        return None
    return jsonify(error="This engine does not serve the contract this app was built for",
                   code="contract_unsupported", verdict=contract_versions.verdict(major),
                   served=list(contract_versions.SERVED_MAJORS)), 400
