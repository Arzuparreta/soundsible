"""The commands channel of contract v1: `POST /api/v1/commands/<verb>` on a Ref.

The body is `commands.CommandRequest`; the answer `commands.CommandResult`,
or `{error, code}`. Every command carries an `Idempotency-Key`
(`shared/commands/receipts.py`): a retry with the same key gets the first
answer, marked `Idempotent-Replayed: true`. This module only translates HTTP;
what each verb does is registered by the products (`shared.commands`).
"""

from __future__ import annotations

import json
from contextlib import suppress

from flask import Blueprint, Response, request

from shared import commands
from shared.commands import paired_devices as _paired_device_commands  # noqa: F401
from shared.commands import receipts
from shared.database import instance_db
from shared.identity import paired_devices
from shared.identity.hardening import get_request_auth_context, rate_limit, require_library_read, require_scope
from shared.identity.user_context import current_user_id
from shared.refs import Ref

commands_bp = Blueprint("commands_v1", __name__)

_INTENTS = ("radio", "autoplay")
_MAX_EXCLUDE = 200


def _answer(body: dict, status: int, *, replayed: bool = False) -> Response:
    response = Response(json.dumps(body) if isinstance(body, dict) else body, status, mimetype="application/json")
    response.headers["Cache-Control"] = "no-store"
    if replayed:
        response.headers["Idempotent-Replayed"] = "true"
    return response


def _error(message: str, code: str, status: int = 400) -> Response:
    return _answer({"error": message, "code": code}, status)


def _arguments(verb: str, body: dict) -> tuple[Ref, dict] | Response:
    try:
        ref = Ref.parse(body.get("ref") if isinstance(body.get("ref"), str) else "")
    except ValueError:
        return _error("ref must be a reference", "invalid_command")
    if verb in ("set_autoplay_default", "set_discovery_learning"):
        if body.keys() != {"ref", "enabled"} or not isinstance(body["enabled"], bool):
            return _error("enabled must be boolean", "invalid_command")
        return ref, {"enabled": body["enabled"]}
    if verb == "revoke_paired_device":
        if body.keys() != {"ref"}:
            return _error("Unexpected paired device command argument", "invalid_command")
        return ref, {}
    if verb == "reset_discovery_profile":
        if body.keys() != {"ref"}:
            return _error("Unexpected profile reset argument", "invalid_command")
        return ref, {}
    if verb == "set_podcast_country":
        if body.keys() != {"ref", "country"} or not isinstance(body["country"], str):
            return _error("country must be a storefront code", "invalid_command")
        return ref, {"country": body["country"]}
    if verb in ("cancel_download_job", "retry_download_job"):
        if body.keys() != {"ref"}:
            return _error("Unexpected download job command argument", "invalid_command")
        return ref, {}
    if verb == "confirm_catalog_download":
        if body.keys() != {"ref", "download_selection"} or not isinstance(body["download_selection"], str):
            return _error("A download selection is required", "invalid_command")
        return ref, {"download_selection": body["download_selection"]}
    args: dict = {}
    if "playlist" in body:
        try:
            args["playlist"] = Ref.parse(body["playlist"] if isinstance(body["playlist"], str) else "")
        except ValueError:
            return _error("playlist must be a reference", "invalid_command")
    if "intent" in body:
        if body["intent"] not in _INTENTS:
            return _error("intent must be radio or autoplay", "invalid_command")
        args["intent"] = body["intent"]
    if "exclude" in body:
        exclude = body["exclude"]
        if not isinstance(exclude, list) or len(exclude) > _MAX_EXCLUDE:
            return _error(f"exclude must be at most {_MAX_EXCLUDE} references", "invalid_command")
        try:
            args["exclude"] = [Ref.parse(value if isinstance(value, str) else "") for value in exclude]
        except ValueError:
            return _error("exclude must hold references", "invalid_command")
    if "limit" in body:
        limit = body["limit"]
        if not isinstance(limit, int) or isinstance(limit, bool) or not 1 <= limit <= 24:
            return _error("limit must be an integer from 1 to 24", "invalid_command")
        args["limit"] = limit
    fields = {
        "create_playlist": ("name",),
        "duplicate_playlist": ("copy_suffix", "numbered_copy_suffix"),
        "update_playlist": ("name", "track_ids", "expected_track_ids", "cover_track_id"),
        "delete_playlist": ("expected_track_ids",),
        "reorder_playlists": ("expected_order", "order"),
    }.get(verb)
    if fields is not None:
        if body.keys() - {"ref", *fields}:
            return _error("Unexpected playlist command argument", "invalid_command")
        args = {field: body[field] for field in fields if field in body}
    return ref, args


@commands_bp.route("/api/v1/commands/<verb>", methods=["POST"])
@rate_limit("commands", limit=120, window_sec=60)
def command(verb: str):
    if verb not in commands.VERBS:
        return _error(f"No command named {verb}", "unknown_command", 404)
    if verb == "revoke_paired_device":
        if not paired_devices.can_manage(get_request_auth_context(), current_user_id()):
            return _error("Account device credential required", "device_credential_required", 403)
        return _run(verb)
    if verb in ("set_autoplay_default", "set_discovery_learning", "reset_discovery_profile"):
        # These personal preferences and history belong to the account that can listen.
        return require_library_read(lambda: _run(verb))()
    return require_scope(commands.SCOPES[verb], allow_trusted_network=True)(lambda: _run(verb))()


def _run(verb: str) -> Response:
    key = request.headers.get(receipts.HEADER)
    if not receipts.valid_key(key):
        return _error(f"{receipts.HEADER} is required: 8 to 128 URL-unreserved characters",
                      "idempotency_key_required")
    body = request.get_json(silent=True)
    if not isinstance(body, dict):
        return _error("The body must be a JSON object", "invalid_command")
    parsed = _arguments(verb, body)
    if isinstance(parsed, Response):
        return parsed
    ref, args = parsed

    user_id = current_user_id() or ""
    db = instance_db()
    claim = receipts.claim(db, user_id, key, receipts.fingerprint(verb, body))
    if claim.replay is not None:
        status, text = claim.replay
        return _answer(text, status, replayed=True)
    if claim.conflict is not None:
        return _error("This key was already used for another command" if claim.conflict == "idempotency_key_reused"
                      else "The command with this key is still running", claim.conflict, 409)
    try:
        answer, status = commands.execute(verb, ref, args), 200
    except commands.CommandError as exc:
        answer, status = {"error": str(exc), "code": exc.code}, exc.status
    except BaseException:
        db.release_command_receipt(user_id, key)
        raise
    text = json.dumps(answer)
    receipts.settle(db, user_id, key, status, text)
    if verb == "revoke_paired_device" and status == 200 and answer["status"] == "done":
        from shared.api import recheck_sockets

        with suppress(Exception):
            recheck_sockets()
    return _answer(text, status)
