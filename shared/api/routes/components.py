"""First-party station component management API (`/api/components/*`)."""

from __future__ import annotations

from flask import Blueprint, jsonify, request

from shared import components
from shared.identity.hardening import rate_limit, require_instance_admin
from shared.identity.user_context import current_user_id

components_bp = Blueprint("components", __name__, url_prefix="")


@components_bp.route("/api/components", methods=["GET"])
@rate_limit("components_status", limit=60, window_sec=60)
def get_components():
    """Return installed/enabled status of base, Soundsible, and Soundsible Classic."""
    return jsonify(components.component_status(current_user_id()))


@components_bp.route("/api/components/<component_id>/install", methods=["POST"])
@require_instance_admin(allow_trusted_network=False)
@rate_limit("components_manage", limit=20, window_sec=60)
def install_station_component(component_id: str):
    """Install/enable a first-party product component (admin only)."""
    try:
        payload = components.install_component(component_id)
    except ValueError as exc:
        return jsonify({"error": str(exc), "code": "invalid_component"}), 400
    return jsonify(payload)


@components_bp.route("/api/components/<component_id>/uninstall", methods=["POST"])
@require_instance_admin(allow_trusted_network=False)
@rate_limit("components_manage", limit=20, window_sec=60)
def uninstall_station_component(component_id: str):
    """Uninstall/disable a non-required component while preserving its data."""
    try:
        payload = components.uninstall_component(component_id)
    except ValueError as exc:
        return jsonify({"error": str(exc), "code": "invalid_component"}), 400
    return jsonify(payload)


@components_bp.route("/api/components/<component_id>/data", methods=["DELETE"])
@require_instance_admin(allow_trusted_network=False)
@rate_limit("components_manage", limit=10, window_sec=60)
def delete_station_component_data(component_id: str):
    """Explicitly delete a component's stored data (requires ``{\"confirm\": true}``)."""
    body = request.get_json(silent=True) or {}
    if body.get("confirm") is not True:
        return jsonify({
            "error": "Explicit confirmation required to delete component data",
            "code": "confirmation_required",
        }), 400
    try:
        payload = components.delete_component_data(component_id)
    except ValueError as exc:
        return jsonify({"error": str(exc), "code": "invalid_component"}), 400
    return jsonify(payload)
