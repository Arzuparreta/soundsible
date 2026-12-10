"""The events channel (E9): every Socket.IO event is in the catalog, with its payload.

`shared/contracts/events/events.schema.json` names every event either side
emits (`ServerEvents`, `ClientEvents`). The `events_contract` fixture
(tests/conftest.py) validates every payload the engine emits in any test; these
tests check that the catalog and the code name the same events, and what a
schema cannot say: the collection events carry the cursor the sync channel
answers after the change.
"""

import ast
import uuid
from pathlib import Path

import pytest

from scripts.contract.schema import ContractError, registry, validate_event
from shared.media import media_paths
from shared import product_hooks
from shared.presence import realtime
from shared.api import app as api_app
from shared.identity.hardening import _rate_limiter
from shared.identity.multiuser_migration import ensure_multiuser_layout
from shared.identity.user_context import user_context
from shared.collection.user_cores import get_user_core, reset_user_cores

ROOT = Path(__file__).resolve().parents[1]
VIDEO = "dQw4w9WgXcQ"


def _catalog(name):
    return set(registry()["events"].defs[name]["properties"])


def _is_socketio(node):
    return (isinstance(node, ast.Name) and node.id == "socketio") or (
        isinstance(node, ast.Attribute) and node.attr == "socketio")


def _emitted_events():
    """Every event name the engine's code emits, by literal: `socketio.emit`, `socketio.call`
    and `emit_to_user` (called directly, as an attribute or through the route `api` dict)."""
    found = {}
    for path in sorted((ROOT / "shared").rglob("*.py")):
        for node in ast.walk(ast.parse(path.read_text(encoding="utf-8"))):
            if not isinstance(node, ast.Call) or not node.args:
                continue
            first = node.args[0]
            if not (isinstance(first, ast.Constant) and isinstance(first.value, str)):
                continue
            callee = node.func
            emits = (
                (isinstance(callee, ast.Name) and callee.id == "emit_to_user")
                or (isinstance(callee, ast.Attribute) and callee.attr == "emit_to_user")
                or (isinstance(callee, ast.Subscript) and isinstance(callee.slice, ast.Constant)
                    and callee.slice.value == "emit_to_user")
                or (isinstance(callee, ast.Attribute) and callee.attr in ("emit", "call") and _is_socketio(callee.value))
            )
            if emits:
                found.setdefault(first.value, f"{path.relative_to(ROOT)}:{node.lineno}")
    return found


def _handled_events():
    """Every event the engine listens for (`@socketio.on("…")`)."""
    names = set()
    for path in sorted((ROOT / "shared").rglob("*.py")):
        for node in ast.walk(ast.parse(path.read_text(encoding="utf-8"))):
            if (isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute) and node.func.attr == "on"
                    and _is_socketio(node.func.value) and node.args and isinstance(node.args[0], ast.Constant)):
                names.add(node.args[0].value)
    return names - {"connect", "disconnect"}


def test_every_event_the_engine_emits_is_in_the_catalog_and_every_catalogued_one_is_emitted():
    emitted = _emitted_events()
    uncatalogued = {name: where for name, where in emitted.items() if name not in _catalog("ServerEvents")}
    assert not uncatalogued, f"emitted but not in events.ServerEvents: {uncatalogued}"
    assert _catalog("ServerEvents") - set(emitted) == set(), "catalogued but never emitted"


def test_every_event_the_engine_listens_for_is_in_the_catalog():
    assert _handled_events() == _catalog("ClientEvents")


def test_every_acknowledged_event_is_in_the_catalog():
    assert _catalog("EventAcks") <= _catalog("ServerEvents") | _catalog("ClientEvents")


@pytest.mark.parametrize("event, args, problem", [
    ("library_changed", ({"cursor": None},), "not in the events catalog"),
    ("library_updated", (), "expected object"),
    ("library_updated", ({"cursor": None}, {}), "2 arguments"),
    ("library_updated", ({"cursor": 3},), "matches no option"),
    ("loudness_updated", ({},), "expected null"),
    ("downloader_update", ({"id": "j", "status": "paused"},), "is not one of"),
])
def test_the_catalog_rejects_what_a_client_could_not_read(event, args, problem):
    with pytest.raises(ContractError, match=problem):
        validate_event(event, args)


@pytest.fixture
def client():
    _rate_limiter._events.clear()
    reset_user_cores()
    yield api_app.test_client()
    _rate_limiter._events.clear()


@pytest.fixture
def emitted(monkeypatch):
    """The events the engine emits during the test, as (event, payload, room)."""
    sent = []
    checked = realtime.socketio.emit  # the events_contract fixture's validating emit

    def record(event, *args, **kwargs):
        sent.append((event, args[0] if args else None, kwargs.get("room")))
        return checked(event, *args, **kwargs)

    monkeypatch.setattr(realtime.socketio, "emit", record)
    return sent


@pytest.fixture
def account(client):
    user_id = ensure_multiuser_layout()["user_id"]
    with user_context(user_id):
        get_user_core(user_id).library
    return user_id


def test_a_collection_event_carries_the_cursor_the_sync_channel_answers_after_the_change(client, account, emitted):
    answer = client.post("/api/v1/commands/save", json={"ref": str(media_paths.catalog_track_ref(VIDEO, "Song", "Artist", 180))},
                         headers={"Idempotency-Key": uuid.uuid4().hex})
    assert answer.status_code == 200, answer.get_json()

    changes = [(payload, room) for event, payload, room in emitted if event == "favourites_updated"]
    assert changes, [event for event, *_ in emitted]
    payload, room = changes[-1]
    assert room == realtime.user_room(account)
    assert payload["cursor"] == client.get("/api/v1/sync").get_json()["cursor"]


def test_a_collection_event_keeps_its_own_fields_next_to_the_cursor(account, emitted):
    realtime.emit_to_user("library_updated", {"cover_changed": True}, user_id=account)
    with user_context(account):
        current = product_hooks.sync_source()[0]()
    assert emitted[-1] == ("library_updated", {"cover_changed": True, "cursor": current}, realtime.user_room(account))


def test_a_collection_event_without_a_sync_source_tells_the_client_to_pull(account, emitted, monkeypatch):
    monkeypatch.setattr(product_hooks, "_sync", None)
    realtime.emit_to_user("saved_entities_updated", user_id=account)
    assert emitted[-1][1] == {"cursor": None}


def test_a_collection_event_whose_cursor_fails_is_still_sent(account, emitted, monkeypatch):
    def broken():
        raise RuntimeError("database gone")

    monkeypatch.setattr(product_hooks, "_sync", (broken, lambda cursor: {}))
    realtime.emit_to_user("library_updated", user_id=account)
    assert emitted[-1][1] == {"cursor": None}


def test_other_events_go_out_as_they_were_given(account, emitted):
    realtime.emit_to_user("discovery_feed_ready", {"limit": 5}, user_id=account)
    assert emitted[-1] == ("discovery_feed_ready", {"limit": 5}, realtime.user_room(account))


def test_download_progress_and_retries_follow_the_catalog(tmp_path, emitted):
    from shared.acquisition.download_queue import DownloadQueueManager

    queue = DownloadQueueManager(storage_path=str(tmp_path / "queue.json"), socketio=realtime.socketio)
    job = queue.add({"song_str": "https://www.youtube.com/watch?v=" + VIDEO})
    claimed = queue.claim(job["id"])
    queue.update_progress(job["id"], attempt=claimed["attempt"], percent=12.5, speed="1.2MiB/s", eta="00:12",
                          phase="downloading", total_bytes=4096)
    queue.update_status(job["id"], "failed", "boom", attempt=claimed["attempt"])
    queue.retry_failed(job["id"])
    updates = [payload for event, payload, _ in emitted if event == "downloader_update"]
    assert {"status": "downloading", "progress_percent": 12.5}.items() <= updates[0].items()
    assert updates[-1] == {"id": job["id"], "status": "pending", "progress_percent": None}
