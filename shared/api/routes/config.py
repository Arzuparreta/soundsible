"""
Player and app config routes.
"""

import json
import logging
import re

from flask import Blueprint, request, jsonify

from shared import atomic_file
from shared.api.errors import api_error
from shared.collection.models import PlayerConfig
from shared.identity.hardening import rate_limit, require_instance_admin
from shared.runtime import get_config_dir

logger = logging.getLogger(__name__)

config_bp = Blueprint("config", __name__, url_prefix="")


def _get_api():
    from shared.collection.user_cores import get_library
    return {"get_library": get_library}


@config_bp.route("/api/config", methods=["GET"])
@require_instance_admin()
@rate_limit("config_get", limit=60, window_sec=60)
def get_config():
    api = _get_api()
    lib = api["get_library"]()
    if lib.config:
        return jsonify(lib.config.to_dict())
    return api_error("Config not found", 404, code="config_not_found")


@config_bp.route("/api/config", methods=["POST"])
@require_instance_admin()
@rate_limit("config_update", limit=30, window_sec=60)
def update_config():
    data = request.get_json(silent=True)
    if not isinstance(data, dict):
        return api_error("Configuration payload must be a JSON object", 400, code="invalid_config")
    config_path = get_config_dir() / "config.json"
    config_path.parent.mkdir(parents=True, exist_ok=True)
    if config_path.exists():
        try:
            with open(config_path, "r", encoding="utf-8") as f:
                existing = json.load(f)
            if not isinstance(existing, dict):
                raise ValueError("Existing configuration is not a JSON object")
        except (OSError, ValueError) as exc:
            logger.error("API: failed to read existing config.json before update: %s", exc)
            return api_error("Could not read existing configuration", 500, code="config_read_failed")
        for k, v in data.items():
            if v is not None:
                existing[k] = v
        data = existing
    try:
        config = PlayerConfig.from_dict(data)
    except (ValueError, TypeError, KeyError) as exc:
        return api_error(str(exc), 400, code="invalid_config")
    atomic_file.replace_contents(config_path, atomic_file.text_pieces([config.to_json()]))
    # Storage backend changed: every account's library manager holds a provider
    # built from this config, so drop them all and let them rebuild on demand.
    from shared.collection.user_cores import reset_user_cores
    reset_user_cores()
    return jsonify({"status": "updated"})


# The desktop shell paints its own first-run, loading and error screens, in its
# own origin (tauri://localhost) and before the engine exists — so it can read
# neither the player's localStorage nor this API when it needs the answer. What
# it can read is this file: shell and engine resolve the same config directory,
# and the shell already loads music_dir.json from it the same way.
#
# The player posts the whole colour table, not just its own colour, so the shell
# never holds a second copy of the palette and a new theme reaches it for free.
APPEARANCE_FILENAME = "theme.json"
_SHELL_PALETTE_KEYS = {
    "bg-base", "bg-elevated", "bg-inset", "hairline", "ink-primary", "ink-secondary",
    "ink-tertiary", "accent", "accent-hover", "accent-ink", "ink-on-accent",
    "danger", "success", "warning",
}


def _valid_appearance_palette(colors):
    return isinstance(colors, dict) and len(colors) <= 32 and all(
        len(key) <= 64 and isinstance(value, str) and re.fullmatch(r"#[0-9a-fA-F]{6}", value)
        for key, value in colors.items()
    )


@config_bp.route("/api/desktop/appearance", methods=["GET"])
@require_instance_admin()
@rate_limit("desktop_appearance_get", limit=60, window_sec=60)
def get_desktop_appearance():
    path = get_config_dir() / APPEARANCE_FILENAME
    try:
        with open(path, "r", encoding="utf-8") as handle:
            return jsonify(json.load(handle))
    except (OSError, ValueError):
        return jsonify({"theme": None, "colors": {}})


@config_bp.route("/api/desktop/appearance", methods=["PUT"])
@require_instance_admin()
@rate_limit("desktop_appearance_put", limit=60, window_sec=60)
def update_desktop_appearance():
    data = request.get_json(silent=True) or {}
    theme = data.get("theme")
    colors = data.get("colors")
    if not isinstance(theme, str) or not theme:
        return api_error("theme must be a non-empty string", 400, code="invalid_appearance")
    if not isinstance(colors, dict) or not all(
        isinstance(name, str) and isinstance(value, str) for name, value in colors.items()
    ):
        return api_error("colors must map theme names to colours", 400, code="invalid_appearance")

    prefs = {"theme": theme, "colors": colors}
    variants = data.get("variants")
    if variants is not None:
        if (
            theme != "custom" or not _valid_appearance_palette(colors)
            or not isinstance(variants, dict) or set(variants) != {"light", "dark"}
            or not all(
                _valid_appearance_palette(palette) and _SHELL_PALETTE_KEYS <= palette.keys()
                for palette in variants.values()
            )
        ):
            return api_error("Invalid desktop appearance variants", 400, code="invalid_appearance")
        prefs["variants"] = variants

    path = get_config_dir() / APPEARANCE_FILENAME
    atomic_file.replace_contents(path, atomic_file.text_pieces([json.dumps(prefs)]))
    return jsonify({"status": "updated"})
