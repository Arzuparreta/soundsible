"""The commands channel (E8): verbs on Refs, sent once with an idempotency key.

Every successful answer goes through the `contract` fixture (tests/conftest.py)
and is validated against `commands.CommandResult`. The handlers run against a
real account library; only the network (the catalog, feeds, the planner's
sources) is replaced.
"""

import hashlib
import time
import uuid

import pytest

from shared import commands
from shared.media import media_paths
from shared.api import app as api_app
from shared.commands import receipts
from shared.database import instance_db
from shared.identity.hardening import _rate_limiter
from shared.main import commands as main_commands
from shared.main import refs as main_refs
from shared.main.pages import cards
from shared.collection.models import PLAYLIST_IDS, LibraryMetadata, Track
from shared.identity.multiuser_migration import ensure_multiuser_layout
from shared.refs import Ref
from shared.identity.user_context import user_context
from shared.collection.user_cores import get_favourites_manager, get_user_core, reset_user_cores

VIDEO = "dQw4w9WgXcQ"
FEED = "https://feeds.example.com/show.xml"
EPISODE = "https://cdn.example.com/episode-1.mp3"


@pytest.fixture
def client():
    _rate_limiter._events.clear()
    reset_user_cores()
    yield api_app.test_client()
    _rate_limiter._events.clear()


def _send(client, verb, body, key=None, **headers):
    return client.post(f"/api/v1/commands/{verb}", json=body,
                       headers={receipts.HEADER: key or uuid.uuid4().hex, **headers})


def _track(track_id, title):
    return Track(id=track_id, title=title, artist="Artist", album="Album", duration=200, file_hash=track_id,
                 original_filename=f"{track_id}.m4a", file_size=10, bitrate=128, format="m4a")


def _seed(**metadata):
    metadata = {"tracks": [], "playlists": {}, **metadata}
    user_id = ensure_multiuser_layout()["user_id"]
    with user_context(user_id):
        library = get_user_core(user_id).library
        library.metadata = LibraryMetadata(version=1, settings={}, **metadata)
        assert library._save_metadata() is True
    return user_id


def _preview(title="Song", artist="Artist", duration=200):
    return str(media_paths.catalog_track_ref(VIDEO, title, artist, duration))


def _counting(monkeypatch, verb="save", kind="item", answers=None):
    """Replace ``verb`` on ``kind`` with a handler that counts its runs and answers from ``answers``."""
    calls = []

    def handler(ref, args):
        calls.append(ref)
        answer = (answers or [])[len(calls) - 1] if answers and len(calls) <= len(answers) else None
        if isinstance(answer, BaseException):
            raise answer
        return commands.result("done")

    monkeypatch.setitem(commands._handlers, (verb, kind), handler)
    return calls


# --- The transport ----------------------------------------------------------------


def test_a_command_without_an_idempotency_key_is_refused(client):
    for headers in ({}, {receipts.HEADER: "short"}, {receipts.HEADER: "has spaces in it"}):
        answer = client.post("/api/v1/commands/save", json={"ref": "item:a"}, headers=headers)
        assert answer.status_code == 400 and answer.get_json()["code"] == "idempotency_key_required"


def test_an_unknown_verb_is_a_404(client):
    answer = _send(client, "delete_everything", {"ref": "item:a"})
    assert answer.status_code == 404 and answer.get_json()["code"] == "unknown_command"


@pytest.mark.parametrize("body", [
    {"ref": "nothing:a"}, {"ref": "item:"}, {}, {"ref": "item:a", "playlist": 3},
    {"ref": "item:a", "intent": "dj"}, {"ref": "item:a", "limit": 0}, {"ref": "item:a", "limit": True},
    {"ref": "item:a", "exclude": ["item:b"] * 201}, {"ref": "item:a", "exclude": ["bad"]},
])
def test_a_malformed_command_is_refused_before_anything_runs(client, monkeypatch, body):
    calls = _counting(monkeypatch, "plan")
    answer = _send(client, "plan", body)
    assert answer.status_code == 400 and answer.get_json()["code"] == "invalid_command"
    assert calls == []


def test_a_verb_that_does_not_apply_to_the_kind_says_so(client):
    answer = _send(client, "subscribe", {"ref": "item:a"})
    assert answer.status_code == 422 and answer.get_json()["code"] == "command_not_applicable"


def test_a_retry_gets_the_first_answer_without_running_again(client, monkeypatch):
    calls = _counting(monkeypatch)
    first = _send(client, "save", {"ref": "item:a"}, key="retry-key-1")
    again = _send(client, "save", {"ref": "item:a"}, key="retry-key-1")

    assert first.status_code == again.status_code == 200 and len(calls) == 1
    assert again.get_json() == first.get_json() == {
        "verb": "save", "ref": "item:a", "status": "done", "item": None, "plan": None}
    assert again.headers["Idempotent-Replayed"] == "true" and "Idempotent-Replayed" not in first.headers
    assert first.headers["Cache-Control"] == "no-store"


def test_a_refusal_is_replayed_too(client):
    first = _send(client, "subscribe", {"ref": "item:a"}, key="refusal-key")
    again = _send(client, "subscribe", {"ref": "item:a"}, key="refusal-key")
    assert first.status_code == again.status_code == 422 and again.headers["Idempotent-Replayed"] == "true"


def test_a_key_used_for_another_command_is_refused(client, monkeypatch):
    calls = _counting(monkeypatch)
    _send(client, "save", {"ref": "item:a"}, key="reused-key-1")
    answer = _send(client, "save", {"ref": "item:b"}, key="reused-key-1")
    assert answer.status_code == 409 and answer.get_json()["code"] == "idempotency_key_reused"
    assert len(calls) == 1


def test_a_retry_while_the_first_attempt_runs_is_told_so(client, monkeypatch):
    seen = []

    def handler(ref, args):
        seen.append(_send(client, "save", {"ref": "item:a"}, key="running-key"))
        return commands.result("done")

    monkeypatch.setitem(commands._handlers, ("save", "item"), handler)
    assert _send(client, "save", {"ref": "item:a"}, key="running-key").status_code == 200
    assert seen[0].status_code == 409 and seen[0].get_json()["code"] == "command_in_progress"


@pytest.mark.parametrize("failure", [commands.CommandError("Upstream down", 502, "download_failed"),
                                     RuntimeError("boom")])
def test_a_server_failure_is_not_kept_so_the_key_can_run_again(client, monkeypatch, failure):
    calls = _counting(monkeypatch, answers=[failure])
    assert _send(client, "save", {"ref": "item:a"}, key="failing-key").status_code >= 500
    again = _send(client, "save", {"ref": "item:a"}, key="failing-key")
    assert again.status_code == 200 and "Idempotent-Replayed" not in again.headers and len(calls) == 2


def test_receipts_are_forgotten_after_a_day_and_unfinished_attempts_after_ten_minutes():
    db = instance_db()
    now = time.time()
    assert db.claim_command_receipt("u", "key-1", "print", now - receipts.KEEP_SEC, 0) is None
    assert db.claim_command_receipt("u", "key-1", "print", 0, 0) == ("print", None, None)
    # The attempt never settled: past the abandon window the key is free again.
    assert db.claim_command_receipt("u", "key-1", "print", 0, now + 1) is None
    db.settle_command_receipt("u", "key-1", 200, "{}")
    assert db.claim_command_receipt("u", "key-1", "print", 0, now + 1) == ("print", 200, "{}")
    assert db.claim_command_receipt("u", "key-1", "print", now + 1, 0) is None
    # Keys belong to an account.
    assert db.claim_command_receipt("v", "key-1", "print", 0, 0) is None


def _token(user_id, scopes):
    raw = uuid.uuid4().hex
    instance_db().create_auth_token(str(uuid.uuid4()), hashlib.sha256(raw.encode()).hexdigest(), name="test",
                                    kind="agent", scopes=list(scopes), user_id=user_id)
    return raw


@pytest.mark.parametrize("scopes, verb, allowed", [
    (("library:read",), "save", False),
    (("library:write",), "save", True),
    (("library:write",), "download", False),
    (("download:add",), "download", True),
    (("library:read",), "plan", True),
])
def test_each_verb_asks_for_its_own_scope(client, monkeypatch, scopes, verb, allowed):
    calls = _counting(monkeypatch, verb)
    token = _token(_seed(), scopes)
    answer = _send(client, verb, {"ref": "item:a"}, Authorization=f"Bearer {token}")
    assert (answer.status_code == 200) is allowed and len(calls) == int(allowed)
    assert allowed or answer.status_code == 403


# --- The vocabulary ---------------------------------------------------------------


def test_the_verbs_and_scopes_are_the_contracts():
    from scripts.contract.schema import registry

    assert set(registry().definition("commands.CommandVerb")[1]["enum"]) == set(commands.VERBS) == set(commands.SCOPES)


def test_every_action_is_carried_out_by_the_device_or_by_a_command():
    from scripts.contract.schema import registry

    actions = set(registry().definition("pages.Action")[1]["enum"])
    assert actions == commands.DEVICE_ACTIONS | set(commands.ACTION_COMMANDS)
    assert not commands.DEVICE_ACTIONS & set(commands.ACTION_COMMANDS)
    assert set(commands.ACTION_COMMANDS.values()) <= set(commands.VERBS)


@pytest.mark.parametrize("offered, kind", [
    (cards.OWNED_SONG, "item"), (cards.CATALOG_SONG, "catalog_track"), (cards.ARTIST, "catalog_artist"),
    (cards.ALBUM, "catalog_album"), (cards.PLAYLIST, "playlist"), (cards.EPISODE, "episode"),
    (("subscribe", "unsubscribe"), "show"),
])
def test_every_action_a_card_offers_has_a_command_for_its_kind(offered, kind):
    for action in offered:
        assert action in commands.DEVICE_ACTIONS or kind in commands.kinds(commands.ACTION_COMMANDS[action]), action


# --- Songs -------------------------------------------------------------------------


def _holds(user_id, keys, *, favourite=False):
    with user_context(user_id):
        manager = get_favourites_manager()
        return manager.is_favourite_keys(keys) if favourite else manager.is_saved_keys(keys)


def test_a_catalog_song_is_saved_once_and_unsaved_once(client):
    user = _seed()
    ref = _preview()
    saved = _send(client, "save", {"ref": ref}).get_json()
    assert saved["status"] == "done" and Ref.parse(saved["item"]).kind == "item"
    assert _holds(user, [f"yt:{VIDEO}"])
    assert _send(client, "save", {"ref": ref}).get_json()["status"] == "unchanged"

    assert _send(client, "unsave", {"ref": ref}).get_json() == {
        "verb": "unsave", "ref": ref, "status": "done", "item": None, "plan": None}
    assert not _holds(user, [f"yt:{VIDEO}"])
    assert _send(client, "unsave", {"ref": ref}).get_json()["status"] == "unchanged"


def test_a_described_song_is_saved_by_its_identifiers_and_favourited(client, monkeypatch):
    resolving = []
    monkeypatch.setattr("shared.main.collection.saved_songs.schedule_resolve", resolving.append)
    user = _seed()
    ref = str(media_paths.catalog_recording_ref("Song", "Artist", 200, {"isrc": "gbx1", "deezer_id": "12"}))

    answer = _send(client, "favourite", {"ref": ref}).get_json()
    assert answer["status"] == "done" and answer["item"]
    assert _holds(user, ["isrc:GBX1"], favourite=True)
    assert resolving and resolving[0]["keys"] == ["deezer:12", "isrc:GBX1"]
    assert _send(client, "favourite", {"ref": ref}).get_json()["status"] == "unchanged"
    assert _send(client, "unfavourite", {"ref": ref}).get_json()["status"] == "done"
    # Unmarking keeps the song saved.
    assert _holds(user, ["isrc:GBX1"]) and not _holds(user, ["isrc:GBX1"], favourite=True)


def test_a_catalog_song_with_no_identity_cannot_be_saved(client):
    _seed()
    ref = str(media_paths.catalog_recording_ref("Song", "Artist", None, {}))
    answer = _send(client, "save", {"ref": ref})
    assert answer.status_code == 422 and answer.get_json()["code"] == "command_not_applicable"


def test_a_song_is_added_to_a_playlist_named_by_its_ref(client):
    _seed(tracks=[_track("a", "First")], playlists={"Road": []})
    playlist = client.get("/api/library").get_json()["settings"][PLAYLIST_IDS]["Road"]

    answer = _send(client, "add_to_playlist", {"ref": _preview(), "playlist": f"playlist:{playlist}"}).get_json()
    assert answer["status"] == "done"
    held = client.get("/api/library").get_json()["playlists"]["Road"]
    assert held == [Ref.parse(answer["item"]).id]

    missing = _send(client, "add_to_playlist", {"ref": "item:a", "playlist": "playlist:nope"})
    assert missing.status_code == 404 and missing.get_json()["code"] == "unknown_ref"
    no_playlist = _send(client, "add_to_playlist", {"ref": "item:a"})
    assert no_playlist.status_code == 400


def test_autoplay_default_command_shares_web_settings_and_is_account_scoped(client, monkeypatch):
    from shared.identity.user_context import current_user_id
    from shared.identity.users import create_user
    from shared.main.listening import discovery_common

    user = _seed()
    other = create_user("autoplay-listener", password="listener-password")["id"]
    reader = {"Authorization": f"Bearer {_token(user, ['library:read'])}"}
    companion = {"Authorization": f"Bearer {_token(other, ['library:read'])}"}
    download_only = {"Authorization": f"Bearer {_token(user, ['download:add'])}"}
    invalidated = []
    monkeypatch.setattr(discovery_common, "_invalidate_personalized_cache", lambda: invalidated.append(current_user_id()))
    endpoint = "/api/discovery/settings"
    verb = "set_autoplay_default"
    body = {"ref": "station:playback", "enabled": False}

    assert "autoplay_settings" in client.get("/api/session", headers=reader).get_json()["capabilities"]
    assert "autoplay_settings" not in client.get("/api/session", headers=download_only).get_json()["capabilities"]
    assert _send(client, verb, body).status_code == 401
    assert _send(client, verb, body, **download_only).status_code == 403
    for invalid in ({"ref": body["ref"]}, {**body, "enabled": 0}, {**body, "enabled": None}, {**body, "limit": 1}):
        assert _send(client, verb, invalid, **reader).status_code == 400
    assert _send(client, verb, {**body, "ref": "station:collection"}, **reader).status_code == 422
    assert invalidated == []

    key = uuid.uuid4().hex
    response = _send(client, verb, body, key, **reader)
    assert response.status_code == 200 and response.get_json()["status"] == "done"
    assert client.get(endpoint, headers=reader).get_json()["autoplay_enabled"] is False
    assert client.get(endpoint, headers=companion).get_json()["autoplay_enabled"] is True
    assert client.patch(endpoint, json={"autoplay_enabled": True}, headers=reader).status_code == 200
    assert _send(client, verb, body, key, **reader).headers["Idempotent-Replayed"] == "true"
    assert client.get(endpoint, headers=reader).get_json()["autoplay_enabled"] is True
    assert invalidated == [user, user]


def test_discovery_learning_commands_share_account_settings_and_reset(client, contract, monkeypatch):
    from shared.identity.user_context import current_user_id
    from shared.identity.users import create_user
    from shared.main.listening import discovery_common, discovery_intelligence

    user = _seed()
    other = create_user("discovery-listener", password="listener-password")["id"]
    headers = {"Authorization": f"Bearer {_token(user, ['library:read'])}"}
    companion = {"Authorization": f"Bearer {_token(other, ['library:read'])}"}
    download_only = {"Authorization": f"Bearer {_token(user, ['download:add'])}"}
    reads = "/api/v1/session/discovery-settings"
    ref = {"ref": "station:discover"}
    toggle = "set_discovery_learning"
    reset = "reset_discovery_profile"
    invalidated = []
    monkeypatch.setattr(discovery_common, "_invalidate_personalized_cache", lambda: invalidated.append(current_user_id()))

    assert "discovery_settings" in client.get("/api/session", headers=headers).get_json()["capabilities"]
    assert "discovery_settings" not in client.get("/api/session", headers=download_only).get_json()["capabilities"]
    assert client.get(reads).status_code == 401
    assert client.get(reads, headers=download_only).status_code == 403
    assert _send(client, reset, ref).status_code == 401
    assert _send(client, toggle, {**ref, "enabled": False}, **download_only).status_code == 403
    assert _send(client, reset, ref, **download_only).status_code == 403
    assert _send(client, toggle, {**ref, "enabled": 0}, **headers).status_code == 400
    assert _send(client, reset, {**ref, "enabled": False}, **headers).status_code == 400
    assert _send(client, reset, {"ref": "station:playback"}, **headers).status_code == 422
    assert invalidated == []

    for account in (user, other):
        with user_context(account):
            discovery_intelligence.emit_discovery_event("music_saved_to_library", {"artist": "Artist", "title": "Song"})
            assert discovery_intelligence.user_db().get_discovery_signals()

    response = _send(client, toggle, {**ref, "enabled": False}, **headers)
    assert response.status_code == 200 and response.get_json()["status"] == "done"
    response = client.get(reads, headers=headers)
    assert response.headers["Cache-Control"] == "no-store"
    assert response.get_json() == {"learning_enabled": False}
    assert client.get("/api/discovery/settings", headers=headers).get_json()["learning_enabled"] is False
    assert client.get(reads, headers=companion).get_json()["learning_enabled"] is True

    key = uuid.uuid4().hex
    response = _send(client, reset, ref, key, **headers)
    assert response.status_code == 200 and response.get_json()["status"] == "done"
    assert _send(client, reset, ref, key, **headers).headers["Idempotent-Replayed"] == "true"
    for account, has_signals in ((user, False), (other, True)):
        with user_context(account):
            assert bool(discovery_intelligence.user_db().get_discovery_signals()) == has_signals
    assert client.get(reads, headers=headers).get_json()["learning_enabled"] is False
    assert invalidated == [user, user]


def test_podcast_country_command_validates_target_country_and_scope(client, monkeypatch):
    from shared.main.podcasts import directory

    user = _seed()
    reader = {"Authorization": f"Bearer {_token(user, ['library:read'])}"}
    writer = {"Authorization": f"Bearer {_token(user, ['library:read', 'library:write'])}"}
    body = {"ref": "station:podcasts", "country": "ES"}
    settings_url = "/api/v1/session/podcast-country"
    settings = client.get(settings_url, headers=reader)
    assert settings.headers["Cache-Control"] == "no-store"
    assert settings.get_json()["country"] == "us"
    assert "es" in settings.get_json()["countries"]
    assert _send(client, "set_podcast_country", body, **reader).status_code == 403
    assert _send(client, "set_podcast_country", {**body, "country": "../gb"}, **writer).status_code == 400
    assert _send(client, "set_podcast_country", {**body, "ref": "station:collection"}, **writer).status_code == 422

    assert _send(client, "set_podcast_country", body, **writer).get_json()["status"] == "done"
    assert client.get(settings_url, headers=reader).get_json()["country"] == "es"
    assert client.get("/api/discovery/settings", headers=reader).get_json()["podcast_country"] == "es"
    response = client.patch("/api/discovery/settings", json={"podcast_country": "gb"}, headers=writer)
    assert response.status_code == 200
    assert client.get(settings_url, headers=reader).get_json()["country"] == "gb"
    monkeypatch.setattr(directory, "top_shows", lambda *_: [])
    monkeypatch.setattr(directory, "top_episodes", lambda *_: [])
    assert client.get("/api/v1/pages/podcasts?country=mx", headers=reader).get_json()["podcasts"]["country"] == "mx"
    assert client.get("/api/v1/pages/podcasts", headers=reader).get_json()["podcasts"]["country"] == "gb"
    download_only = {"Authorization": f"Bearer {_token(user, ['download:add'])}"}
    assert client.get("/api/v1/pages/podcasts", headers=download_only).status_code == 403
    assert client.get(settings_url, headers=download_only).status_code == 403


def test_playlist_editing_capability_and_commands_require_write_scope(client):
    user = _seed()
    verbs = {
        "create_playlist": {"ref": "station:collection", "name": "New"},
        "duplicate_playlist": {"ref": "playlist:missing", "copy_suffix": " (copy)",
                               "numbered_copy_suffix": " (copy {n})"},
        "update_playlist": {"ref": "playlist:missing", "expected_track_ids": [], "name": "Rename"},
        "delete_playlist": {"ref": "playlist:missing", "expected_track_ids": []},
        "reorder_playlists": {"ref": "station:collection", "expected_order": [], "order": []},
    }
    reader = {"Authorization": f"Bearer {_token(user, ['library:read'])}"}
    assert {"playlist_editing", "playlist_reordering", "playlist_duplication"}.isdisjoint(
        client.get("/api/session", headers=reader).get_json()["capabilities"]
    )
    for verb, body in verbs.items():
        assert _send(client, verb, body, **reader).status_code == 403
    writer = {"Authorization": f"Bearer {_token(user, ['library:write'])}"}
    assert {"playlist_editing", "playlist_reordering", "playlist_duplication"}.issubset(
        client.get("/api/session", headers=writer).get_json()["capabilities"]
    )
    assert _send(client, "create_playlist", verbs["create_playlist"], **writer).status_code == 200


def test_playlist_editing_is_unavailable_without_main(client, monkeypatch):
    from shared import components

    _seed()
    original = components.is_component_enabled
    monkeypatch.setattr(components, "is_component_enabled",
                        lambda component: component != components.MAIN_COMPONENT and original(component))
    assert {"playlist_editing", "playlist_reordering", "playlist_duplication"}.isdisjoint(
        client.get("/api/session").get_json()["capabilities"]
    )
    response = _send(client, "create_playlist", {"ref": "station:collection", "name": "New"})
    assert response.status_code == 422
    assert response.get_json()["code"] == "command_not_applicable"


def test_playlist_commands_share_the_stable_ref_with_legacy_edits(client):
    _seed()
    collection = {"ref": "station:collection", "name": " Road "}
    created = _send(client, "create_playlist", collection)
    assert created.status_code == 200
    result = created.get_json()
    ref = result["item"]
    assert Ref.parse(ref).kind == "playlist"
    assert _send(client, "create_playlist", collection).status_code == 409

    assert _send(client, "update_playlist", {
        "ref": ref, "expected_track_ids": [], "name": "Travel",
    }).status_code == 200
    legacy = client.patch("/api/library/playlists/Travel", json={"name": "Trip"}).get_json()
    assert legacy["settings"][PLAYLIST_IDS]["Trip"] == Ref.parse(ref).id

    delete = {"ref": ref, "expected_track_ids": []}
    assert _send(client, "delete_playlist", delete).status_code == 200
    replacement = _send(client, "create_playlist", {**collection, "name": "Trip"}).get_json()
    assert replacement["item"] != ref
    assert _send(client, "delete_playlist", delete).status_code == 404
    assert _send(client, "update_playlist", {**delete, "name": "Old"}).status_code == 404


def test_playlist_artwork_shares_the_web_setting_and_validates_membership(client):
    user = _seed(tracks=[_track("a", "One"), _track("b", "Two")], playlists={"Road": ["a", "b"]})
    sync = "/api/v1/sync"
    snapshot = client.get(sync).get_json()
    playlist = snapshot["playlists"][0]
    ids = [row["item_id"] for ref in playlist["items"] for row in snapshot["items"] if row["ref"] == ref]
    assert len(ids) == 2
    edit = {"ref": playlist["ref"], "expected_track_ids": ids, "cover_track_id": ids[1]}

    reader = {"Authorization": f"Bearer {_token(user, ['library:read'])}"}
    assert "playlist_artwork" not in client.get("/api/session", headers=reader).get_json()["capabilities"]
    assert _send(client, "update_playlist", edit, **reader).status_code == 403
    assert _send(client, "update_playlist", {**edit, "cover_track_id": "missing"}).status_code == 400
    assert _send(client, "update_playlist", {**edit, "expected_track_ids": ids[::-1]}).status_code == 409

    assert _send(client, "update_playlist", edit).status_code == 200
    assert client.get(sync, query_string={"cursor": snapshot["cursor"]}).get_json()["settings"]["playlist_covers"] == {
        "Road": ids[1],
    }
    legacy = client.patch("/api/library/playlists/Road", json={"cover_track_id": ids[0]})
    assert legacy.get_json()["settings"]["playlist_covers"] == {"Road": ids[0]}
    assert client.get(sync).get_json()["settings"]["playlist_covers"] == {"Road": ids[0]}
    assert _send(client, "update_playlist", {**edit, "cover_track_id": ""}).status_code == 200
    assert not client.get(sync).get_json()["settings"].get("playlist_covers")


def test_reorder_playlists_shares_sync_and_web_order_and_rejects_stale_edits(client):
    _seed(playlists={"Road": ["old id", "old id"], "Home": [], "10": []})
    sync = client.get("/api/v1/sync").get_json()
    initial = [playlist["name"] for playlist in sync["playlists"]]
    assert initial == ["10", "Home", "Road"]

    reordered = ["Road", "10", "Home"]
    request = {"ref": "station:collection", "expected_order": initial, "order": reordered}
    assert _send(client, "reorder_playlists", {**request, "order": ["Road", "Road", "10"]}).status_code == 400
    assert _send(client, "reorder_playlists", {"ref": request["ref"], "order": reordered}).status_code == 400
    assert _send(client, "reorder_playlists", request).status_code == 200
    updated = client.get("/api/v1/sync", query_string={"cursor": sync["cursor"]}).get_json()
    assert [playlist["name"] for playlist in updated["playlists"]] == reordered
    assert {playlist["name"]: playlist["ref"] for playlist in updated["playlists"]} == {
        playlist["name"]: playlist["ref"] for playlist in sync["playlists"]
    }
    legacy = client.get("/api/library").get_json()
    assert legacy["playlists"]["Road"] == ["old id", "old id"]
    assert legacy["settings"]["playlist_order"] == reordered

    web_request = {"expected_order": reordered, "order": initial}
    assert client.patch("/api/library/playlist-edits", json=web_request).status_code == 200
    assert client.patch("/api/library/playlist-edits", json=web_request).status_code == 409
    stale = _send(client, "reorder_playlists", {**request, **web_request})
    assert stale.status_code == 409
    assert stale.get_json()["code"] == "playlist_conflict"
    assert [playlist["name"] for playlist in client.get("/api/v1/sync").get_json()["playlists"]] == initial


def test_playlist_updates_use_the_exact_order_and_occurrence_count(client):
    original = ["old id", "raw:legacy", "old id"]
    _seed(playlists={"Road": original})
    document = client.get("/api/v1/sync").get_json()
    playlist, = document["playlists"]
    ref = playlist["ref"]
    item_ids_by_ref = {row["ref"]: row["item_id"] for row in document["items"]}
    snapshot = playlist.get("item_ids")
    if snapshot is None:
        snapshot = [item_ids_by_ref[item] for item in playlist["items"]]
    assert snapshot == original
    expected = {"ref": ref, "expected_track_ids": snapshot}

    for invalid in (["old id"] * 3, ["new id"]):
        response = _send(client, "update_playlist", {
            **expected, "track_ids": invalid, "name": "Invalid",
        })
        assert response.status_code == 400
    assert _send(client, "update_playlist", {"ref": ref, "track_ids": []}).status_code == 400
    assert _send(client, "delete_playlist", {"ref": ref, "expected_track_ids": [1]}).status_code == 400
    assert _send(client, "delete_playlist", {
        **expected, "expected_track_ids": ["old id", "old id", "raw:legacy"],
    }).status_code == 409
    assert client.get("/api/library").get_json()["playlists"] == {"Road": original}

    reordered = ["raw:legacy", "old id"]
    assert _send(client, "update_playlist", {**expected, "track_ids": reordered}).status_code == 200
    assert _send(client, "update_playlist", {**expected, "name": "Stale"}).status_code == 409
    assert _send(client, "delete_playlist", expected).status_code == 409
    assert client.get("/api/library").get_json()["playlists"] == {"Road": reordered}


def test_duplicate_playlist_copies_current_canonical_members_and_allocates_names(client):
    _seed(tracks=[_track("a", "One"), _track("b", "Two")],
          playlists={"Road": ["a", "b", "a", "legacy"], "Route (copie 2)": []})
    snapshot = client.get("/api/v1/sync").get_json()
    source = next(playlist for playlist in snapshot["playlists"] if playlist["name"] == "Road")
    members = client.get("/api/library").get_json()["playlists"]["Road"]
    reordered = [members[1], members[0], members[2], members[3]]
    renamed = client.patch("/api/library/playlists/Road", json={"name": "Route", "track_ids": reordered})
    assert renamed.status_code == 200, renamed.get_json()
    body = {"ref": source["ref"], "copy_suffix": " (copie)", "numbered_copy_suffix": " (copie {n})"}
    assert _send(client, "duplicate_playlist", {**body, "track_ids": []}).status_code == 400
    assert _send(client, "duplicate_playlist", {**body, "numbered_copy_suffix": " (copie)"}).status_code == 400
    assert _send(client, "duplicate_playlist", {**body, "ref": "playlist:missing"}).status_code == 404

    key = uuid.uuid4().hex
    first = _send(client, "duplicate_playlist", body, key)
    assert first.status_code == 200, first.get_json()
    replay = _send(client, "duplicate_playlist", body, key)
    assert replay.headers["Idempotent-Replayed"] == "true"
    assert replay.get_json() == first.get_json()
    second = _send(client, "duplicate_playlist", body)
    assert second.status_code == 200, second.get_json()

    current = client.get("/api/v1/sync", query_string={"cursor": snapshot["cursor"]}).get_json()
    lists = {playlist["name"]: playlist for playlist in current["playlists"]}
    assert set(lists) == {"Route", "Route (copie 2)", "Route (copie)", "Route (copie 3)"}
    for name, response in [("Route (copie)", first), ("Route (copie 3)", second)]:
        copy = lists[name]
        assert copy["ref"] == response.get_json()["item"]
        assert copy["ref"] != source["ref"]
        assert copy["items"] == [source["items"][i] for i in (1, 0, 2, 3)]
    legacy = client.get("/api/library").get_json()["playlists"]
    assert legacy["Route"] == legacy["Route (copie)"] == legacy["Route (copie 3)"] == reordered
    assert first.get_json()["item"] != second.get_json()["item"]


def test_duplicate_playlist_rolls_back_name_and_members_on_persistence_failure(client, monkeypatch):
    user = _seed(tracks=[_track("a", "One")], playlists={"Road": ["a"]})
    before = client.get("/api/v1/sync").get_json()
    source, = before["playlists"]
    emitted = []
    monkeypatch.setattr("shared.presence.realtime.emit_to_user", emitted.append)

    def fail_write(*args):
        raise RuntimeError("disk failed")

    monkeypatch.setattr("shared.collection.library_changes.sync_source", fail_write)
    response = _send(client, "duplicate_playlist", {
        "ref": source["ref"], "copy_suffix": " (copy)", "numbered_copy_suffix": " (copy {n})",
    })
    assert response.status_code == 503, response.get_json()
    assert emitted == []
    with user_context(user):
        assert list(get_user_core(user).library.metadata.playlists) == ["Road"]
    reset_user_cores()
    assert client.get("/api/v1/sync").get_json() == before


def test_failed_playlist_edit_preserves_the_previous_snapshot(client, monkeypatch):
    user = _seed(playlists={"Road": ["legacy"], "Existing": []})
    with user_context(user):
        library = get_user_core(user).library
    ref = f"playlist:{library.metadata.playlist_id('Road')}"
    body = {"ref": ref, "expected_track_ids": ["legacy"], "track_ids": []}
    assert _send(client, "update_playlist", {**body, "name": "Existing"}).status_code == 409
    calls = []
    monkeypatch.setattr("shared.presence.realtime.emit_to_user", calls.append)
    monkeypatch.setattr(library, "_save_metadata", lambda **kwargs: False)
    library.last_save_error = "library_conflict"
    response = _send(client, "update_playlist", {**body, "name": "Lost"})
    assert response.status_code == 409
    assert response.get_json()["code"] == "library_conflict"
    assert calls == []
    assert library.metadata.playlists == {"Road": ["legacy"], "Existing": []}
    assert library.metadata.playlist_id("Road") == Ref.parse(ref).id


@pytest.mark.parametrize("answer, status, expected", [
    ({"status": "queued", "queue_id": "q1"}, 200, (200, "queued")),
    ({"status": "needs_review", "candidates": []}, 200, (200, "needs_review")),
    ({"status": "failed", "reason": "not_found"}, 404, (404, "recording_not_found")),
    ({"status": "failed", "reason": "search_error"}, 502, (502, "download_failed")),
])
def test_a_catalog_song_download_asks_for_the_audio_it_names(client, monkeypatch, answer, status, expected):
    asked = []
    monkeypatch.setattr("shared.main.catalog.acquisition.save_recording",
                        lambda data: asked.append(data) or (answer, status))
    _seed()
    sent = _send(client, "download", {"ref": _preview("Song", "Artist", 200)})

    assert asked == [{"title": "Song", "artist": "Artist", "duration": 200, "confirm_video_id": VIDEO,
                      "identity_keys": [f"yt:{VIDEO}"]}]
    body = sent.get_json()
    assert sent.status_code == expected[0] and (body.get("status") or body.get("code")) == expected[1]


def test_a_described_song_download_carries_only_its_identifiers(client, monkeypatch):
    asked = []
    monkeypatch.setattr("shared.main.catalog.acquisition.save_recording",
                        lambda data: asked.append(data) or ({"status": "queued"}, 200))
    _seed()
    ref = str(media_paths.catalog_recording_ref("Song", "Artist", None, {"isrc": "GBX1"}))
    assert _send(client, "download", {"ref": ref}).get_json()["status"] == "queued"
    assert asked == [{"title": "Song", "artist": "Artist", "duration": None, "external_ids": {"isrc": "GBX1"}}]


def test_catalog_download_review_queues_only_the_chosen_candidate(client, contract, monkeypatch):
    from types import SimpleNamespace

    from shared.identity.users import create_user
    from shared.main.catalog import acquisition, download_review

    user = _seed()
    other = create_user("other-downloader", password="listener-password")["id"]
    headers = {"Authorization": f"Bearer {_token(user, ['download:add'])}"}
    other_headers = {"Authorization": f"Bearer {_token(other, ['download:add'])}"}
    reader = {"Authorization": f"Bearer {_token(user, ['library:read'])}"}
    queued = []
    resolutions = []
    now = [1000]
    monkeypatch.setattr(download_review, "time", lambda: now[0])
    candidates = [
        {"id": VIDEO, "title": "Song (Studio)", "channel": "Artist", "confidence": 0.6},
        {"id": "abcdefghijk", "title": "Song (Live)", "channel": "Festival"},
        {"id": "invalid", "title": "Invalid"},
    ]

    def resolve(*args, **kwargs):
        resolutions.append(kwargs)
        return candidates[0], candidates

    monkeypatch.setattr(acquisition.catalog_resolution, "resolve_candidates", resolve)
    monkeypatch.setattr(acquisition.catalog_service, "engine_api", lambda: {
        "get_downloader": None,
        "parse_intake_item": lambda item: (item, None),
        "queue_manager_dl": SimpleNamespace(
            is_processing=True, add=lambda item, user_id: queued.append((item, user_id)) or {"id": "job"}
        ),
        "user_id": user,
    })

    ref = str(media_paths.catalog_recording_ref("Song", "Artist", 200, {"isrc": "GBX1"}, ambiguous=True))
    response = _send(client, "download", {"ref": ref}, **headers)
    assert response.status_code == 200
    review = response.get_json()
    assert review["status"] == "needs_review"
    choices = review["download_candidates"]
    assert [(row["video_id"], row["title"], row["channel"]) for row in choices] == [
        (VIDEO, "Song (Studio)", "Artist"), ("abcdefghijk", "Song (Live)", "Festival")
    ]
    assert queued == []
    assert resolutions == [{
        "external_ids": {"isrc": "GBX1"}, "warm_preview": False, "recording_ambiguous": True,
    }]

    verb = "confirm_catalog_download"
    body = {"ref": ref, "download_selection": choices[1]["selection"]}
    assert _send(client, verb, body, **reader).status_code == 403
    assert _send(client, verb, {"ref": ref}, **headers).status_code == 400
    for invalid_body, auth in [
        (body, other_headers),
        ({**body, "ref": str(media_paths.catalog_recording_ref("Other Song", "Artist", 200))}, headers),
        ({**body, "download_selection": choices[1]["selection"].replace("abcdefghijk", VIDEO)}, headers),
    ]:
        invalid = _send(client, verb, invalid_body, **auth)
        assert invalid.status_code == 409
        assert invalid.get_json()["code"] == "stale_download_selection"
    assert queued == []

    key = uuid.uuid4().hex
    confirmed = _send(client, verb, body, key, **headers)
    assert confirmed.status_code == 200
    assert confirmed.get_json()["status"] == "queued"
    assert _send(client, verb, body, key, **headers).get_json() == confirmed.get_json()
    assert len(queued) == len(resolutions) == 1
    item, owner = queued[0]
    assert owner == user
    assert item["video_id"] == "abcdefghijk"
    assert item["metadata_evidence"]["external_ids"] == {"isrc": "GBX1"}

    api = acquisition.catalog_service.engine_api()
    api["parse_intake_item"] = lambda item: (None, "Invalid source audio")
    monkeypatch.setattr(acquisition.catalog_service, "engine_api", lambda: api)
    rejected = _send(client, verb, body, **headers)
    assert rejected.status_code == 422
    assert rejected.get_json()["code"] == "download_failed"

    now[0] += 601
    stale = _send(client, verb, body, **headers)
    assert stale.status_code == 409
    assert stale.get_json()["code"] == "stale_download_selection"
    assert len(queued) == 1


def test_a_downloaded_item_is_not_downloaded_again(client):
    _seed(tracks=[_track("a", "First")])
    assert _send(client, "download", {"ref": "item:a"}).get_json()["status"] == "unchanged"


def test_a_saved_song_downloads_from_its_video_as_itself(client, monkeypatch):
    queued = []
    monkeypatch.setattr("shared.acquisition.download_pump.enqueue",
                        lambda items, user_id: queued.extend(items) or ([{"index": 0}], []))
    _seed()
    item = Ref.parse(_send(client, "save", {"ref": _preview()}).get_json()["item"])

    assert _send(client, "download", {"ref": str(item)}).get_json()["status"] == "queued"
    assert queued[0]["video_id"] == VIDEO and queued[0]["identity_keys"][:2] == [f"item:{item.id}", f"yt:{VIDEO}"]


# --- Plans ----------------------------------------------------------------------------


def _plan(intent, items):
    """A `dj.ListeningPlanResponse` holding ``items``, as `music_plan.build_music_plan` answers."""
    return {
        "v": 1, "plan_id": "plan-1", "intent": intent, "profile": "balanced", "seed_identity": VIDEO,
        "degraded": False, "pool_counts": {"local": 0, "related": 4, "discovery": 0}, "generated_at": 1765238400.0,
        "items": [{"id": f"song-{index}", "source": "preview", "source_pool": "related",
                   "recommendation_identity": f"song-{index}", "recommendation_source": intent, **item}
                  for index, item in enumerate(items)],
    }


def test_a_plan_seeds_from_the_ref_and_gives_every_song_its_playable(client, monkeypatch):
    built = []

    def build(data):
        built.append(data)
        return _plan(data["intent"], [
            {"track_id": "a", "title": "Owned", "artist": "A"},
            {"youtube_id": VIDEO, "title": "Preview", "artist": "B", "duration": 180},
            {"title": "Described", "artist": "C", "external_ids": {"isrc": "GBX2", "spotify": "s"}},
            {"title": "", "artist": ""},
        ]), 200

    monkeypatch.setitem(commands._handlers, ("plan", "catalog_track"), main_commands._planner(build))
    _seed()
    owned = str(Ref("item", "a"))
    other = str(media_paths.catalog_recording_ref("Other", "D", None, {"deezer_id": "77"}))

    answer = _send(client, "plan", {"ref": _preview("Seed", "Artist", 200), "exclude": [owned, other],
                                    "limit": 5}).get_json()

    assert built[0]["seed"] == {"title": "Seed", "artist": "Artist", "duration": 200, "youtube_id": VIDEO}
    assert built[0]["intent"] == "radio" and built[0]["limit"] == 5
    assert set(built[0]["exclude"]) >= {VIDEO, "a", "music:deezer:77"}
    items = answer["plan"]["items"]
    assert items[0]["playable"]["media"] == media_paths.audio_path("item:a")
    assert Ref.parse(items[1]["playable"]["ref"]) == media_paths.catalog_track_ref(VIDEO, "Preview", "B", 180)
    described = media_paths.catalog_track_source(Ref.parse(items[2]["playable"]["ref"]).id)
    assert described["evidence"] == {"isrc": "GBX2"}
    assert "playable" not in items[3]


def test_a_plan_that_fails_says_why(client, monkeypatch):
    monkeypatch.setitem(commands._handlers, ("plan", "catalog_track"),
                        main_commands._planner(lambda data: ({"error": "seed is required"}, 400)))
    _seed()
    answer = _send(client, "plan", {"ref": _preview()})
    assert answer.status_code == 400 and answer.get_json()["code"] == "plan_failed"


# --- Artists, albums and shows ----------------------------------------------------------


def test_artists_and_albums_are_bookmarked_where_the_web_would_open_them(client):
    from shared.main.collection import saved_entities

    user = _seed()
    artist = str(main_refs.catalog_artist_ref("Sigur Rós", "123"))
    album = str(main_refs.catalog_album_ref("Ágætis byrjun", "Sigur Rós", "456"))

    assert _send(client, "save", {"ref": artist}).get_json()["status"] == "done"
    assert _send(client, "save", {"ref": album}).get_json()["status"] == "done"
    assert _send(client, "save", {"ref": artist}).get_json()["status"] == "unchanged"
    with user_context(user):
        held = {entry["kind"]: entry for entry in saved_entities.get_entries()}
    assert held["artist"]["destination"] == "/artist/Sigur%20R%C3%B3s?view=discover&deezer_id=123"
    assert held["album"]["destination"] == (
        "/album/%C3%81g%C3%A6tis%20byrjun?artist=Sigur+R%C3%B3s&view=discover&deezer_id=456")
    assert held["artist"]["keys"] == ["artist:deezer:123"]

    assert _send(client, "unsave", {"ref": artist}).get_json()["status"] == "done"
    assert _send(client, "unsave", {"ref": artist}).get_json()["status"] == "unchanged"


def test_an_album_download_reads_the_album_the_ref_names(client, monkeypatch):
    asked = []
    monkeypatch.setattr("shared.main.catalog.acquisition.download_album",
                        lambda deezer_id, user_id: asked.append(deezer_id) or {"id": "job"})
    monkeypatch.setattr("shared.main.catalog.profiles.album_profile",
                        lambda *args: ({"deezer_id": "999"}, False))
    _seed()
    named = str(main_refs.catalog_album_ref("Album", "Artist", "456"))
    unnamed = str(main_refs.catalog_album_ref("Album", "Artist"))
    assert _send(client, "download", {"ref": named}).get_json()["status"] == "queued"
    assert _send(client, "download", {"ref": unnamed}).get_json()["status"] == "queued"
    assert asked == ["456", "999"]


def test_a_show_is_followed_once(client, monkeypatch):
    from shared.main.podcasts import subscriptions as podcast_subscriptions

    followed = []

    monkeypatch.setattr(podcast_subscriptions, "subscribe",
                        lambda rss_url, **_: followed.append(rss_url) or {"id": "p1", "rss_url": rss_url})
    _seed()
    show = str(main_refs.show_ref(FEED))
    assert _send(client, "subscribe", {"ref": show}).get_json()["status"] == "done"
    assert followed == [FEED]
    assert _send(client, "unsubscribe", {"ref": show}).get_json()["status"] == "unchanged"


def test_a_followed_show_is_not_followed_again_and_is_unfollowed(client):
    _seed(podcast_subscriptions=[{"id": "p1", "title": "The Show", "author": "Host", "rss_url": FEED}])
    show = str(main_refs.show_ref(FEED))
    assert _send(client, "subscribe", {"ref": show}).get_json()["status"] == "unchanged"
    assert _send(client, "unsubscribe", {"ref": show}).get_json()["status"] == "done"
    assert client.get("/api/library").get_json().get("podcast_subscriptions", []) == []


def test_a_show_or_episode_the_engine_did_not_sign_is_unknown(client):
    _seed()
    for verb, ref in (("subscribe", "show:forged"), ("download", "episode:forged")):
        answer = _send(client, verb, {"ref": ref})
        assert answer.status_code == 404 and answer.get_json()["code"] == "unknown_ref"


def test_an_episode_download_is_described_by_its_feed(client, monkeypatch):
    from shared.main.podcasts import rss as podcast_rss

    queued = []
    monkeypatch.setattr("shared.acquisition.download_pump.enqueue",
                        lambda items, user_id: queued.extend(items) or ([{"index": 0}], []))
    monkeypatch.setattr(podcast_rss, "fetch_feed_body", lambda url: podcast_rss.FeedPage(b"<rss/>", None))
    monkeypatch.setattr(podcast_rss, "parse_feed", lambda xml, url: (
        {"title": "The Show", "image_url": "https://img.example.com/show.jpg"},
        [{"guid": "g1", "title": "Episode One", "enclosure_url": EPISODE, "duration_sec": 600, "image": ""}]))
    _seed()

    answer = _send(client, "download", {"ref": str(main_refs.episode_ref(EPISODE, FEED))})
    assert answer.get_json()["status"] == "queued"
    assert queued == [{
        "source_type": "podcast_enclosure", "enclosure_url": EPISODE, "guid": "g1", "title": "Episode One",
        "show_title": "The Show", "thumbnail_url": "https://img.example.com/show.jpg", "duration_sec": 600,
        "podcast_feed_id": "", "podcast_rss_url": FEED,
    }]


def test_discovery_feedback_uses_recording_aliases_and_replays_undo_target(client, contract):
    from shared.database import user_db
    from shared.main.listening.discovery_feedback import feedback_ref
    from shared.main.listening.discovery_intelligence import recommendation_multiplier

    user = _seed()
    song = {"title": "Été", "artist": "Artist", "external_ids": {"deezer_id": "100", "isrc": "US-AAA-00-00001"}}
    ref = feedback_ref(song)
    other_song = {**song, "external_ids": {"deezer_id": "101", "isrc": "USAAA0000002"}}
    assert ref == feedback_ref(song) and ref != feedback_ref(other_song)
    body = {"ref": str(ref)}
    first = _send(client, "not_interested", body, key="song-feedback")
    retry = _send(client, "not_interested", body, key="song-feedback")
    assert first.status_code == retry.status_code == 200
    assert retry.headers["Idempotent-Replayed"] == "true"
    answer = first.get_json()
    assert answer == retry.get_json() and answer["status"] == "done"
    undo_ref = answer["undo_ref"]
    assert Ref.parse(undo_ref).kind == "discovery_feedback_undo"

    with user_context(user):
        assert len(user_db().get_discovery_events()) == 1
        assert recommendation_multiplier("music:deezer:100") < 1
        assert recommendation_multiplier("music:isrc:usaaa0000001") < 1
        assert recommendation_multiplier("music:deezer:101", other_song) == 1

    undone = _send(client, "undo_discovery_feedback", {"ref": undo_ref}, key="song-feedback-undo")
    repeated = _send(client, "undo_discovery_feedback", {"ref": undo_ref}, key="song-feedback-undo")
    assert undone.status_code == repeated.status_code == 200
    assert repeated.headers["Idempotent-Replayed"] == "true"
    with user_context(user):
        assert recommendation_multiplier("music:deezer:100") == 1


def test_discovery_artist_feedback_is_account_scoped_and_respects_learning(client):
    from shared.database import user_db
    from shared.identity.users import create_user
    from shared.main.listening.discovery_feedback import feedback_ref
    from shared.main.listening.discovery_intelligence import artist_recommendation_multiplier, save_discovery_settings

    user = _seed()
    other = create_user("listener", password="listener-password")["id"]
    owner_headers = {"Authorization": f"Bearer {_token(user, ['library:write'])}"}
    other_headers = {"Authorization": f"Bearer {_token(other, ['library:write'])}"}
    reader_headers = {"Authorization": f"Bearer {_token(user, ['library:read'])}"}
    row = {"artists": ["Café Tacvba", "Guest"], "external_ids": {"deezer_artist_id": 42}}
    ref = feedback_ref(row, artist=True)
    assert ref == feedback_ref({"artist": "Cafe Tacvba", "deezer_artist_id": "42"}, artist=True)
    assert ref != feedback_ref({"artist": "Cafe Tacvba", "deezer_artist_id": "99"}, artist=True)
    assert feedback_ref({"artist": "Cafe Tacvba"}, artist=True)
    assert feedback_ref({"title": "Song"}, artist=True) is None
    body = {"ref": str(ref)}

    assert _send(client, "less_from_artist", body, **reader_headers).status_code == 403
    result = _send(client, "less_from_artist", body, **owner_headers)
    assert result.status_code == 200 and result.get_json()["status"] == "done"
    undo = {"ref": result.get_json()["undo_ref"]}
    assert _send(client, "undo_discovery_feedback", undo, **other_headers).status_code == 404
    with user_context(other):
        assert user_db().get_discovery_events() == []
    with user_context(user):
        assert artist_recommendation_multiplier("", deezer_artist_id="42") < 1
        assert artist_recommendation_multiplier("Cafe Tacvba") < 1
        assert artist_recommendation_multiplier("Guest") == 1

    assert _send(client, "undo_discovery_feedback", undo, **owner_headers).status_code == 200
    with user_context(user):
        assert artist_recommendation_multiplier("Cafe Tacvba") == 1
        save_discovery_settings({"learning_enabled": False})
    disabled = _send(client, "less_from_artist", body, **owner_headers)
    assert disabled.status_code == 200 and disabled.get_json()["status"] == "unchanged"
    assert "undo_ref" not in disabled.get_json()
    with user_context(user):
        assert len(user_db().get_discovery_events()) == 1


def test_discovery_feedback_rejects_malformed_and_wrong_kind_refs(client):
    from shared.main.listening.discovery_feedback import feedback_ref

    _seed()
    song_ref = feedback_ref({"title": "Song", "artist": "Artist"})
    assert _send(client, "less_from_artist", {"ref": str(song_ref)}).status_code == 422
    forged = str(song_ref).rsplit(".", 1)[0] + ".forged"
    assert _send(client, "not_interested", {"ref": forged}).status_code == 404
    assert _send(client, "undo_discovery_feedback", {"ref": "discovery_feedback_undo:bogus"}).status_code == 404
    assert feedback_ref({"title": "曲" * 400, "artist": "歌" * 220}) is None


def test_station_download_queue_shares_account_jobs_and_commands(client, contract, monkeypatch, tmp_path):
    from shared.acquisition import download_pump
    from shared.acquisition.download_queue import DownloadQueueManager
    from shared.identity.users import create_user

    user = _seed()
    other = create_user("queue-listener", password="listener-password")["id"]
    queue = DownloadQueueManager(tmp_path / "queue.json")
    monkeypatch.setattr(download_pump, "queue_manager_dl", queue)
    wakes = []
    monkeypatch.setattr(download_pump, "start_downloader_pump", lambda: wakes.append(True))
    reader = {"Authorization": f"Bearer {_token(user, ['library:read'])}"}
    manager = {"Authorization": f"Bearer {_token(user, ['library:read', 'download:add'])}"}
    stranger = {"Authorization": f"Bearer {_token(other, ['library:read', 'download:add'])}"}
    endpoint = "/api/v1/downloads/queue"

    pending = queue.add({"song_str": "Pending"}, user_id=user)
    running = queue.add({"display_title": "Running", "display_artist": "Artist"}, user_id=user)
    failed = queue.add({"podcast_title": "Interrupted episode", "podcast_show_title": "Show"}, user_id=user)
    queue.add({"song_str": "Private job"}, user_id=other)
    queue.update_status(running["id"], "downloading")
    queue.update_progress(running["id"], percent=42.5, phase="preparing")
    queue.update_status(failed["id"], "interrupted")
    assert "download_queue" in client.get("/api/session", headers=reader).get_json()["capabilities"]
    assert client.get(endpoint, headers={"Authorization": f"Bearer {_token(user, ['download:add'])}"}).status_code == 403

    response = client.get(endpoint, headers=manager)
    payload = response.get_json()
    assert response.headers["Cache-Control"] == "no-store"
    active, waiting, interrupted = payload["jobs"]
    assert (active["title"], active["progress_percent"], active["phase"]) == ("Running", 42.5, "preparing")
    assert waiting["title"] == "Pending"
    assert interrupted["subtitle"] == "Show"
    assert interrupted["actions"] == ["retry_download_job", "cancel_download_job"]
    assert all(not job["actions"] for job in client.get(endpoint, headers=reader).get_json()["jobs"])
    assert [job["title"] for job in client.get(endpoint, headers=stranger).get_json()["jobs"]] == ["Private job"]

    cancel = {"ref": active["ref"]}
    retry = {"ref": interrupted["ref"]}
    assert _send(client, "cancel_download_job", cancel, **reader).status_code == 403
    assert _send(client, "cancel_download_job", cancel, **stranger).status_code == 404
    assert _send(client, "retry_download_job", retry, **stranger).status_code == 404
    assert _send(client, "retry_download_job", {"ref": waiting["ref"]}, **manager).status_code == 404
    key = uuid.uuid4().hex
    retried = _send(client, "retry_download_job", retry, key=key, **manager).get_json()
    assert retried["status"] == "queued"
    assert _send(client, "retry_download_job", retry, key=key, **manager).get_json() == retried
    assert wakes == [True]
    cancelled = _send(client, "cancel_download_job", cancel, **manager).get_json()
    assert cancelled["status"] == "done"
    assert [(job["id"], job["status"]) for job in queue.list_items(user)] == [
        (pending["id"], "pending"),
        (failed["id"], "pending"),
    ]
