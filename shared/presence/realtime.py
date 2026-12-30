"""The Socket.IO server and the per-account rooms events go to.

The server is created here without an application; `shared.api` binds it to
the Flask app. Anything that tells clients about a change (downloads, the
library, loudness) imports it from here instead of from the Flask module.

Every event either side emits, and its payload, is in the events catalog
(`shared/contracts/events/events.schema.json`, `ServerEvents` and
`ClientEvents`); tests validate every emitted payload against it.
"""

from __future__ import annotations

import logging
import time
from typing import Any, Optional

from flask_socketio import SocketIO

logger = logging.getLogger(__name__)

socketio = SocketIO()

USER_ROOM_PREFIX = "user:"
WATCH_ROOM_PREFIX = "watch:"


def server_now_ms() -> int:
    """Current server wall clock in epoch milliseconds."""
    return int(round(time.time() * 1000))


def user_room(user_id: str) -> str:
    """Socket.IO room carrying one person's library and downloader events."""
    return f"{USER_ROOM_PREFIX}{user_id}"


def watch_room(scope: str, device_id: str) -> str:
    """Socket.IO room carrying live playback publications for one device."""
    return f"{WATCH_ROOM_PREFIX}{scope}:{device_id}"


def emit_device_updated(scope: str, device: dict[str, Any], *, now_ms: Optional[int] = None) -> None:
    """Broadcast a device row change to its account's sockets."""
    if not scope or not device:
        return
    try:
        socketio.emit(
            "device_updated",
            {"device": device, "server_now_ms": server_now_ms() if now_ms is None else now_ms},
            room=user_room(scope),
        )
    except Exception:
        logger.warning("API: Socket.IO emit failed for event=device_updated scope=%s", scope, exc_info=True)


def emit_device_state(scope: str, device_id: str, payload: dict[str, Any]) -> None:
    """Push an accepted playback publication to sockets watching that device."""
    if not scope or not device_id or not payload:
        return
    try:
        socketio.emit("device_state", payload, room=watch_room(scope, device_id))
    except Exception:
        logger.warning("API: Socket.IO emit failed for event=device_state scope=%s device=%s", scope, device_id, exc_info=True)


#: The events that announce a change to the account's collection. Each carries
#: the sync cursor naming the collection after the change (`events.CollectionChanged`).
COLLECTION_EVENTS = frozenset({"library_updated", "favourites_updated", "saved_entities_updated"})


def collection_cursor(user_id: str) -> Optional[str]:
    """The sync cursor of one account's collection, or None when it cannot be named.

    None tells the client to pull: an event is never held back, or failed, for
    want of a cursor.
    """
    from shared import product_hooks
    from shared.identity.user_context import user_context

    source = product_hooks.sync_source()
    if source is None:
        return None
    try:
        with user_context(user_id):
            return source[0]()
    except Exception:
        logger.debug("API: could not name the collection of %s for an event", user_id, exc_info=True)
        return None


def emit_to_user(event: str, payload: Any = None, *, user_id: Optional[str] = None) -> None:
    """Emit a personal event to one account's sockets.

    Library and downloader updates describe somebody's private library, so they
    are never broadcast. With no account resolvable the event is dropped rather
    than sent to everyone — a lost refresh beats a leak.

    A collection event (`COLLECTION_EVENTS`) gets the collection's sync cursor
    added here, so no call site can forget it.
    """
    from shared.identity.user_context import current_user_id

    uid = user_id or current_user_id()
    if not uid:
        logger.debug("API: dropping %s emit with no user bound", event)
        return
    if event in COLLECTION_EVENTS:
        payload = {**(payload or {}), "cursor": collection_cursor(uid)}
    room = user_room(uid)
    try:
        if payload is None:
            socketio.emit(event, room=room)
        else:
            socketio.emit(event, payload, room=room)
    except Exception:
        logger.warning("API: Socket.IO emit failed for event=%s room=%s", event, room, exc_info=True)
