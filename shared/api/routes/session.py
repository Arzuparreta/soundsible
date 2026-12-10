"""The session handshake (`GET /api/session`), read by every client when it connects.

It sits outside every contract major so that an app of any age can reach it,
and it only ever grows. Shape: `session.SessionResponse` in
`shared/contracts/api/session.schema.json`.
"""

from __future__ import annotations

from flask import Blueprint, g, jsonify, request

from shared import capabilities, components, contract_versions
from shared.identity.hardening import ALL_SCOPES, SCOPE_LIBRARY_READ, get_request_auth_context, rate_limit
from shared.identity.users import get_user, instance_requires_login
from shared.version import resolve_version

session_bp = Blueprint("session", __name__)


def _scopes(user_id: str | None) -> set[str]:
    """What this request may do, by the same rules the routes apply."""
    context = get_request_auth_context(allow_trusted_network=True)
    if context:
        return set(ALL_SCOPES) if context.get("kind") == "owner" else set(context.get("scopes") or ())
    # No credential, yet the identity gate bound an account (a single account
    # without a password): the routes without a scope answer it, and only those.
    return {SCOPE_LIBRARY_READ} if user_id else set()


@session_bp.route("/api/session", methods=["GET"])
@rate_limit("session", limit=120, window_sec=60)
def session():
    # An unreadable header is refused before any route runs (`check_contract_header`).
    major = contract_versions.requested_major(request.headers.get(contract_versions.HEADER))
    user_id = g.get("request_user_id")
    user = get_user(user_id) if user_id else None
    scopes = _scopes(user_id) if user else set()
    account = None
    if user:
        account = {
            "id": user["id"],
            "username": user["username"],
            "display_name": user["display_name"],
            "role": user["role"],
            "scopes": sorted(scopes),
        }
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
        "capabilities": capabilities.allowed(capabilities.offered(), scopes),
    })


def check_contract_header():
    """Refuse a request that declares a major this engine does not serve.

    The app learns the same from the handshake, which always answers; any
    other route gives it the verdict instead of an answer it cannot read.
    """
    if not request.path.startswith("/api/"):
        return None
    major = contract_versions.requested_major(request.headers.get(contract_versions.HEADER))
    if major is None:
        return jsonify(error=f"{contract_versions.HEADER} must be a contract major",
                       code="contract_invalid"), 400
    if request.path.rstrip("/") == "/api/session" or major in contract_versions.SERVED_MAJORS:
        return None
    return jsonify(error="This engine does not serve the contract this app was built for",
                   code="contract_unsupported", verdict=contract_versions.verdict(major),
                   served=list(contract_versions.SERVED_MAJORS)), 400
