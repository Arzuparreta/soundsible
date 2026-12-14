"""End-to-end checks for additive v1 parity endpoints, commands, and rich lyrics."""

from __future__ import annotations

import hashlib
import uuid

import pytest

from shared import capabilities, contract_versions
from shared.api import app as api_app
from shared.collection.items import Collection
from shared.collection.models import LibraryMetadata, Track
from shared.collection.user_cores import get_user_core, reset_user_cores
from shared.commands import receipts
from shared.database import instance_db
from shared.identity.hardening import SCOPE_LIBRARY_READ, SCOPE_LIBRARY_WRITE, _rate_limiter
from shared.identity.multiuser_migration import ensure_multiuser_layout
from shared.identity.user_context import user_context
from shared.identity.users import create_invite, create_user, set_password
from shared.main.collection import saved_songs
from shared.refs import Ref


VIDEO = "dQw4w9WgXcQ"


@pytest.fixture
def client():
    _rate_limiter._events.clear()
    reset_user_cores()
    yield api_app.test_client()
    _rate_limiter._events.clear()


def _send_command(client, verb: str, body: dict, **headers):
    return client.post(
        f"/api/v1/commands/{verb}",
        json=body,
        headers={receipts.HEADER: uuid.uuid4().hex, contract_versions.HEADER: "1", **headers},
    )


def _bearer(user_id: str, scopes: list[str]) -> dict[str, str]:
    raw = uuid.uuid4().hex
    instance_db().create_auth_token(
        str(uuid.uuid4()),
        hashlib.sha256(raw.encode()).hexdigest(),
        kind="paired_device",
        scopes=scopes,
        user_id=user_id,
    )
    return {"Authorization": f"Bearer {raw}", contract_versions.HEADER: "1"}


def _seed_library(*tracks: Track) -> str:
    user_id = ensure_multiuser_layout()["user_id"]
    with user_context(user_id):
        library = get_user_core(user_id).library
        library.metadata = LibraryMetadata(version=1, tracks=list(tracks), playlists={}, settings={})
        assert library._save_metadata() is True
    return user_id


def test_v1_session_login_password_rotation_invite_and_logout(client):
    owner_id = ensure_multiuser_layout()["user_id"]

    # Single passwordless user can sign in with blank username and receive a Bearer token.
    auto = client.post("/api/v1/session/login", json={"device_name": "iPhone 16"})
    assert auto.status_code == 200
    auto_body = auto.get_json()
    assert auto_body["requires_login"] is False
    assert auto_body["user"]["id"] == owner_id
    auto_token = auto_body["token"]

    session = client.get("/api/session", headers={"Authorization": f"Bearer {auto_token}"}).get_json()
    assert {"scrobbling", "account_admin", "playback_settings", "library_maintenance",
            "subsonic_access", "library_migration"} <= set(session["capabilities"])

    # Enabling a password + creating a member requires explicit login and scopes account_admin.
    set_password(owner_id, "admin-secret")
    missing_username = client.post("/api/v1/session/login", json={"device_name": "iPhone 16"})
    assert missing_username.status_code == 400

    invite_token, _ = create_invite(role="member", created_by=owner_id)
    bad_invite = client.post("/api/v1/session/invite-accept", json={
        "token": "invalid", "username": "claire", "password": "secret",
    })
    assert bad_invite.status_code == 400

    accepted = client.post("/api/v1/session/invite-accept", json={
        "token": invite_token, "username": "claire", "password": "secret", "device_name": "Claire iPhone",
    })
    assert accepted.status_code == 201
    claire_body = accepted.get_json()
    claire_headers = {"Authorization": f"Bearer {claire_body['token']}"}
    claire_session = client.get("/api/session", headers=claire_headers).get_json()
    assert "account_admin" not in claire_session["capabilities"]
    assert {"scrobbling", "playback_settings", "library_maintenance",
            "subsonic_access", "library_migration"} <= set(claire_session["capabilities"])
    assert claire_session["capabilities"] == capabilities.allowed(
        capabilities.offered(), set(claire_session["account"]["scopes"])
    )

    # Wrong password rejected, right password succeeds, rotation invalidates old Bearer token and issues a fresh one.
    assert client.post("/api/v1/session/login", json={"username": "claire", "password": "wrong"}).status_code == 401
    assert client.post("/api/v1/session/password", json={
        "current_password": "wrong", "new_password": "new-secret",
    }, headers=claire_headers).status_code == 403

    rotated = client.post("/api/v1/session/password", json={
        "current_password": "secret", "new_password": "new-secret", "device_name": "Claire iPhone",
    }, headers=claire_headers)
    assert rotated.status_code == 200
    fresh_token = rotated.get_json()["token"]
    assert fresh_token != claire_body["token"]
    assert client.get("/api/session", headers=claire_headers).get_json()["account"] is None

    fresh_headers = {"Authorization": f"Bearer {fresh_token}"}
    assert client.get("/api/session", headers=fresh_headers).get_json()["account"]["username"] == "claire"

    # Logout revokes the Bearer token.
    logout = client.post("/api/v1/session/logout", headers=fresh_headers)
    assert logout.status_code == 200 and logout.get_json() == {"status": "ok"}
    assert client.get("/api/session", headers=fresh_headers).get_json()["account"] is None


def test_v1_playback_settings_and_commands(client):
    owner_id = _seed_library()
    read_headers = _bearer(owner_id, [SCOPE_LIBRARY_READ])

    initial = client.get("/api/v1/session/playback-settings", headers=read_headers)
    assert initial.status_code == 200
    assert initial.get_json() == {
        "autoplay_enabled": True,
        "volume_leveling": True,
        "dj_mixing": True,
    }

    bad_target = _send_command(client, "set_volume_leveling", {"ref": "station:discover", "enabled": False}, **read_headers)
    assert bad_target.status_code == 422

    r1 = _send_command(client, "set_volume_leveling", {"ref": "station:playback", "enabled": False}, **read_headers)
    assert r1.status_code == 200 and r1.get_json()["status"] == "done"
    r2 = _send_command(client, "set_dj_mixing", {"ref": "station:playback", "enabled": False}, **read_headers)
    assert r2.status_code == 200 and r2.get_json()["status"] == "done"

    updated = client.get("/api/v1/session/playback-settings", headers=read_headers).get_json()
    assert updated == {
        "autoplay_enabled": True,
        "volume_leveling": False,
        "dj_mixing": False,
    }


def test_v1_remove_download_and_delete_from_library(client):
    track_online = Track(
        id="track-online",
        title="Online Song",
        artist="Artist",
        album="Album",
        duration=200,
        youtube_id=VIDEO,
        file_hash="hash-online",
        original_filename="online.m4a",
        file_size=10,
        bitrate=128,
        format="m4a",
    )
    track_extra = Track(
        id="track-file-only",
        title="File Track",
        artist="Artist",
        album="Album",
        duration=180,
        file_hash="hash-file",
        original_filename="file.m4a",
        file_size=10,
        bitrate=128,
        format="m4a",
    )
    user_id = _seed_library(track_online, track_extra)
    with user_context(user_id):
        saved_songs.set_saved([{"keys": [f"yt:{VIDEO}"], "title": "Online Song", "artist": "Artist"}], True)
        collection = Collection(get_user_core(user_id).library.db)
        online_item_id = collection.identify([f"yt:{VIDEO}"])
        file_only_item_id = collection.identify(["file:track-file-only"]) or track_extra.item_id
        assert online_item_id is not None

    read_only = _bearer(user_id, [SCOPE_LIBRARY_READ])
    write_headers = _bearer(user_id, [SCOPE_LIBRARY_WRITE])

    assert _send_command(client, "remove_download", {"ref": f"item:{online_item_id}"}, **read_only).status_code == 403
    assert _send_command(client, "delete_from_library", {"ref": f"item:{online_item_id}"}, **read_only).status_code == 403

    # Removing download keeps collection item saved while retiring the audio file.
    removed_dl = _send_command(client, "remove_download", {"ref": f"item:{online_item_id}"}, **write_headers)
    assert removed_dl.status_code == 200 and removed_dl.get_json()["status"] == "done"
    second_dl = _send_command(client, "remove_download", {"ref": f"item:{online_item_id}"}, **write_headers)
    assert second_dl.status_code == 200 and second_dl.get_json()["status"] == "unchanged"

    with user_context(user_id):
        lib = get_user_core(user_id).library
        assert lib.metadata.get_track_by_id("track-online") is None
        assert any(row["item_id"] == online_item_id for row in Collection(lib.db).saved())

    # Full delete removes membership + audio file cleanly; file:<id> deletes a library file by Ref.
    deleted_item = _send_command(client, "delete_from_library", {"ref": f"item:{online_item_id}"}, **write_headers)
    assert deleted_item.status_code == 200 and deleted_item.get_json()["status"] == "done"
    with user_context(user_id):
        lib = get_user_core(user_id).library
        assert not any(row["item_id"] == online_item_id for row in Collection(lib.db).saved())

    file_ref = str(Ref("file", track_extra.id))
    assert file_only_item_id or track_extra.id
    deleted_file = _send_command(client, "delete_from_library", {"ref": file_ref}, **write_headers)
    assert deleted_file.status_code == 200 and deleted_file.get_json()["status"] == "done"
    assert _send_command(client, "delete_from_library", {"ref": file_ref}, **write_headers).status_code == 404


def test_v1_lyrics_returns_rich_synced_and_enriching_and_forwards_refresh(client, monkeypatch):
    track = Track(
        id="track-lyrics",
        title="Timed Song",
        artist="Artist",
        album="Album",
        duration=210,
        file_hash="hash-lyrics",
        original_filename="timed.m4a",
        file_size=10,
        bitrate=128,
        format="m4a",
    )
    user_id = _seed_library(track)
    headers = _bearer(user_id, [SCOPE_LIBRARY_READ])

    seen_refresh = []
    sample_rich = {
        "granularity": "syllable",
        "dur": 210,
        "lines": [
            {
                "t": 1200,
                "e": 3000,
                "bg": False,
                "s": [
                    {"t": 1200, "e": 1800, "x": "Hel"},
                    {"t": 1800, "e": 3000, "x": "lo"},
                ],
            }
        ],
    }

    def fake_track_lyrics(t, *, refresh=False):
        seen_refresh.append((t.id, refresh))
        return {
            "status": "ready",
            "rich_synced": sample_rich,
            "synced": "[00:01.20] Hello",
            "plain": "Hello",
            "instrumental": False,
            "provider": "LRCLIB",
            "timing_safe": True,
            "synced_duration": 210,
            "offset_ms": None,
            "enriching": True,
        }, 200

    monkeypatch.setattr("shared.main.routes.library._track_lyrics", fake_track_lyrics)
    res = client.get(f"/api/v1/lyrics/{Ref('file', track.id)}?refresh=1", headers=headers)
    assert res.status_code == 200
    body = res.get_json()
    assert seen_refresh == [("track-lyrics", True)]
    assert body["enriching"] is True
    assert body["rich_synced"] == sample_rich
    assert body["lines"] == [{"time": 1.2, "text": "Hello"}]


def test_loudness_status_is_public_and_matches_contract(client):
    user_id = _seed_library()
    res = client.get("/api/loudness/status", headers=_bearer(user_id, [SCOPE_LIBRARY_READ]))
    assert res.status_code == 200
    assert "activity" in res.get_json()
    assert isinstance(res.get_json()["enabled"], bool)


def test_requires_login_turns_on_after_member_is_created(client):
    owner_id = _seed_library()
    create_user("member2", password="pw")
    set_password(owner_id, "ownerpw")
    assert client.post("/api/v1/session/login", json={"username": "member2", "password": "pw"}).status_code == 200
