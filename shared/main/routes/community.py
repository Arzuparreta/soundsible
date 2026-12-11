"""Local Station bridge to the public Soundsible Community service."""

from __future__ import annotations

import os
import ipaddress
import socket
from urllib.parse import urlparse

import requests
from flask import Blueprint, jsonify, request

from shared.main.live.community_identity import load_or_create_identity, signed_request
from shared.identity.hardening import current_user, current_user_id_from_request, rate_limit

community_bp = Blueprint("community", __name__, url_prefix="")

OFFICIAL_COMMUNITY_URL = "https://live.84-247-161-82.sslip.io"
TAILSCALE_NETWORK = ipaddress.ip_network("100.64.0.0/10")


def _enabled_flag(value: str | None) -> bool:
    return str(value or "").strip().lower() in {"1", "true", "yes", "on"}


def _valid_https_origin(value: str) -> str | None:
    """Return a canonical HTTPS origin, rejecting every URL-shaped extension."""
    if not value or value != value.strip() or any(char.isspace() for char in value):
        return None
    try:
        parsed = urlparse(value)
        port = parsed.port
    except ValueError:
        return None
    if (
        parsed.scheme != "https"
        or not parsed.hostname
        or parsed.username is not None
        or parsed.password is not None
        or parsed.path not in {"", "/"}
        or parsed.params
        or parsed.query
        or parsed.fragment
    ):
        return None
    host = parsed.hostname
    if ":" in host and not host.startswith("["):
        host = f"[{host}]"
    return f"https://{host}{f':{port}' if port is not None else ''}"


def community_configuration() -> dict:
    if _enabled_flag(os.getenv("SOUNDSIBLE_COMMUNITY_DISABLED")):
        return {
            "enabled": False,
            "api_url": None,
            "source": "disabled",
            "state": "disabled",
            "error": {
                "code": "community_disabled",
                "message": "Community is disabled by this station",
            },
        }
    override = os.getenv("SOUNDSIBLE_COMMUNITY_URL")
    if override is not None and override.strip():
        origin = _valid_https_origin(override)
        if origin is None:
            return {
                "enabled": False,
                "api_url": None,
                "source": "custom",
                "state": "invalid",
                "error": {
                    "code": "community_invalid_url",
                    "message": "SOUNDSIBLE_COMMUNITY_URL must be an HTTPS origin without credentials, path, query or fragment",
                },
            }
        return {
            "enabled": True,
            "api_url": origin,
            "source": "custom",
            "state": "available",
            "error": None,
        }
    return {
        "enabled": True,
        "api_url": OFFICIAL_COMMUNITY_URL,
        "source": "official",
        "state": "available",
        "error": None,
    }


def community_url() -> str:
    return str(community_configuration().get("api_url") or "")


def _secure_station_origin() -> str | None:
    configured = _valid_https_origin(os.getenv("SOUNDSIBLE_HTTPS_URL", ""))
    if configured:
        return configured
    try:
        host = (urlparse(f"//{request.host}").hostname or "").rstrip(".").lower()
    except ValueError:
        return None
    if host.endswith(".ts.net"):
        # Already the MagicDNS name, opened on the engine's port: Tailscale
        # Serve publishes HTTPS for it on 443.
        return f"https://{host}"
    try:
        address = ipaddress.ip_address(host)
        if address not in TAILSCALE_NETWORK:
            return None
        hostname = socket.gethostbyaddr(str(address))[0].rstrip(".").lower()
    except (OSError, ValueError):
        return None
    if not hostname.endswith(".ts.net"):
        return None
    return f"https://{hostname}"


def _safe_error(response: requests.Response) -> tuple[dict, int]:
    try:
        payload = response.json()
    except Exception:
        payload = {"error": "Community service unavailable"}
    return payload if isinstance(payload, dict) else {"error": "Community request failed"}, response.status_code


def _remote(method: str, path: str, body: dict | None = None):
    resolved = community_configuration()
    base = str(resolved.get("api_url") or "")
    if not base:
        error = resolved.get("error") or {
            "code": "community_disabled",
            "message": "Community is unavailable",
        }
        return jsonify({"error": error["message"], "code": error["code"]}), 503
    user_id = current_user_id_from_request()
    profile = current_user()
    if not user_id or not profile:
        return jsonify({"error": "Authentication required"}), 401

    payload = dict(body or {})
    payload["profile"] = {
        "display_name": profile.get("display_name") or profile.get("username") or "DJ",
        "avatar_color": profile.get("avatar_color"),
    }
    encoded, headers = signed_request(user_id, method, path, payload)
    try:
        response = requests.request(
            method,
            f"{base}{path}",
            data=encoded,
            headers=headers,
            timeout=(4, 12),
        )
    except requests.RequestException:
        return jsonify({"error": "Community service unavailable", "code": "community_unreachable"}), 502
    if not response.ok:
        payload, status = _safe_error(response)
        return jsonify(payload), status
    if response.status_code == 204 or not response.content:
        return "", response.status_code
    try:
        payload = response.json()
    except (TypeError, ValueError, requests.JSONDecodeError):
        return jsonify({
            "error": "Community service returned an invalid response",
            "code": "community_invalid_response",
        }), 502
    return jsonify(payload), response.status_code


@community_bp.get("/api/community/config")
@rate_limit("community_config", limit=120, window_sec=60)
def config():
    resolved = community_configuration()
    base = str(resolved.get("api_url") or "")
    identity = None
    user_id = current_user_id_from_request()
    if base and user_id:
        public = load_or_create_identity(user_id)
        identity = {"community_id": public["community_id"]}
    if base:
        try:
            response = requests.get(f"{base}/health", timeout=(2, 4))
            if not response.ok:
                raise requests.RequestException(f"health returned {response.status_code}")
        except requests.RequestException:
            resolved["state"] = "unavailable"
            resolved["error"] = {
                "code": "community_unreachable",
                "message": "Community relay is currently unreachable",
            }
    secure_origin = _secure_station_origin()
    return jsonify({
        **resolved,
        "identity": identity,
        **({"secure_url": secure_origin} if secure_origin else {}),
    })


@community_bp.post("/api/community/sessions")
@rate_limit("community_create", limit=12, window_sec=60)
def create_session():
    data = request.get_json(silent=True) or {}
    return _remote("POST", "/v1/sessions", {"title": str(data.get("title") or "")})


@community_bp.post("/api/community/sessions/<session_id>/resume")
@rate_limit("community_resume", limit=30, window_sec=60)
def resume_session(session_id: str):
    return _remote("POST", f"/v1/sessions/{session_id}/resume")


@community_bp.patch("/api/community/sessions/<session_id>")
@rate_limit("community_update", limit=30, window_sec=60)
def update_session(session_id: str):
    data = request.get_json(silent=True) or {}
    return _remote("PATCH", f"/v1/sessions/{session_id}", {"title": str(data.get("title") or "")})


@community_bp.delete("/api/community/sessions/<session_id>")
@rate_limit("community_end", limit=30, window_sec=60)
def end_session(session_id: str):
    data = request.get_json(silent=True) or {}
    if not isinstance(data, dict):
        return jsonify({"error": "Invalid session condition"}), 400
    token = data.get("if_host_token")
    if token is not None and (not isinstance(token, str) or not 1 <= len(token) <= 512):
        return jsonify({"error": "Invalid session condition"}), 400
    return _remote("DELETE", f"/v1/sessions/{session_id}", {"if_host_token": token} if token is not None else None)


@community_bp.get("/api/community/open")
@rate_limit("community_open", limit=60, window_sec=60)
def open_community():
    """A constrained redirect target for native/open-in-browser affordances."""
    resolved = community_configuration()
    base = str(resolved.get("api_url") or "")
    if not base:
        error = resolved.get("error") or {"message": "Community is unavailable"}
        return jsonify({"error": error["message"]}), 503
    return jsonify({"url": base})
