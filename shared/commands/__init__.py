"""Commands: what a client asks the engine to change, on a Ref (`commands.CommandRequest`).

A command is a verb from a closed list applied to a Ref, sent once with an
idempotency key (`receipts.py`) and answered with `commands.CommandResult`
(docs/internal/platform/CONTRACT.md#commands). This package is the vocabulary
and the registry; a product registers a handler for each verb and Ref kind it
can execute. Handlers call services and return plain dicts; they import
neither Flask nor routes.

A Page offers Actions (`pages.Action`). Some are carried out on the device
(`DEVICE_ACTIONS`: playing, queueing, opening, sharing); the rest name the
command that carries them out (`ACTION_COMMANDS`).
"""

from __future__ import annotations

from typing import Any, Callable, Mapping

from shared.refs import Ref

VERBS = ("save", "unsave", "favourite", "unfavourite", "download", "subscribe", "unsubscribe",
         "add_to_playlist", "plan", "create_playlist", "duplicate_playlist", "update_playlist", "delete_playlist", "reorder_playlists",
         "not_interested", "less_from_artist", "undo_discovery_feedback", "set_podcast_country",
         "cancel_download_job", "retry_download_job", "set_autoplay_default", "set_volume_leveling", "set_dj_mixing",
         "set_discovery_learning", "reset_discovery_profile", "revoke_paired_device", "confirm_catalog_download",
         "remove_download", "delete_from_library")

#: Actions the device carries out with what it already holds (the Program, its navigation).
DEVICE_ACTIONS = frozenset({"open", "play", "play_next", "add_to_queue", "share", "start_dj", "keep_offline"})
#: Actions the engine carries out, and the command each one is.
ACTION_COMMANDS = {
    "save": "save", "unsave": "unsave", "favourite": "favourite", "unfavourite": "unfavourite",
    "download": "download", "subscribe": "subscribe", "unsubscribe": "unsubscribe",
    "add_to_playlist": "add_to_playlist", "start_radio": "plan",
    "not_interested": "not_interested", "less_from_artist": "less_from_artist",
}

#: The scope an account needs for each verb (`shared/identity/hardening.py`).
SCOPES = {verb: "library:write" for verb in VERBS} | {
    "download": "download:add",
    "confirm_catalog_download": "download:add",
    "cancel_download_job": "download:add",
    "retry_download_job": "download:add",
    "plan": "library:read",
    "set_autoplay_default": "library:read",
    "set_volume_leveling": "library:read",
    "set_dj_mixing": "library:read",
    "set_discovery_learning": "library:read",
    "reset_discovery_profile": "library:read",
}

Args = Mapping[str, Any]
Handler = Callable[[Ref, Args], dict]

_handlers: dict[tuple[str, str], Handler] = {}


class CommandError(Exception):
    """The command cannot be carried out; ``code`` says why, for the client."""

    def __init__(self, message: str, status: int = 400, code: str = "command_failed"):
        super().__init__(message)
        self.status = status
        self.code = code


def register(verb: str, kind: str, handler: Handler) -> None:
    if verb not in VERBS:
        raise ValueError(f"{verb} is not a command")
    _handlers[(verb, kind)] = handler


def kinds(verb: str) -> set[str]:
    """The Ref kinds ``verb`` can be applied to in this installation."""
    return {kind for registered, kind in _handlers if registered == verb}


def execute(verb: str, ref: Ref, args: Args) -> dict:
    """Carry out ``verb`` on ``ref``: the handler's answer, with ``verb`` and ``ref``."""
    handler = _handlers.get((verb, ref.kind))
    if handler is None:
        raise CommandError(f"{verb} does not apply to {ref.kind}", 422, "command_not_applicable")
    return {"verb": verb, "ref": str(ref), "item": None, "plan": None, **handler(ref, args)}


def result(status: str, **extra: Any) -> dict:
    """A handler's answer: ``done``, ``unchanged``, ``queued`` or ``needs_review``."""
    return {"status": status, **extra}
