"""The session handshake every client reads at connect (E3)."""

import hashlib
import uuid

import pytest

from shared import capabilities, components, contract_versions
from shared.api import app as api_app
from shared.contract_versions import HEADER
from shared.database import instance_db
from shared.identity.hardening import SCOPE_LIBRARY_READ, SCOPE_PLAYBACK_CONTROL, _rate_limiter
from shared.identity.multiuser_migration import ensure_multiuser_layout
from shared.collection.user_cores import reset_user_cores
from shared.identity.users import create_user, set_password


@pytest.fixture
def client():
    _rate_limiter._events.clear()
    reset_user_cores()
    yield api_app.test_client()
    _rate_limiter._events.clear()


def _login_required():
    summary = ensure_multiuser_layout()
    set_password(summary["user_id"], "hunter22")
    return create_user("ana", password="secret123")


def _bearer(user_id, scopes):
    token = uuid.uuid4().hex
    instance_db().create_auth_token(str(uuid.uuid4()), hashlib.sha256(token.encode()).hexdigest(),
                                    kind="paired_device", scopes=scopes, user_id=user_id)
    return {"Authorization": f"Bearer {token}"}


def test_an_anonymous_app_learns_the_versions_and_that_it_must_sign_in(client):
    _login_required()
    body = client.get("/api/session").get_json()
    assert body["contract"] == {"current": contract_versions.CURRENT_MAJOR,
                                "served": list(contract_versions.SERVED_MAJORS),
                                "client": 0, "verdict": "ok"}
    assert body["requires_login"] is True
    assert (body["account"], body["products"], body["capabilities"]) == (None, [], [])
    assert body["engine_version"]


def test_a_signed_in_account_gets_its_scopes_products_and_capabilities(client):
    _login_required()
    client.post("/api/auth/login", json={"username": "ana", "password": "secret123"})
    body = client.get("/api/session", headers={HEADER: "1"}).get_json()
    assert body["contract"]["verdict"] == "ok" and body["contract"]["client"] == 1
    assert body["account"]["username"] == "ana"
    assert SCOPE_LIBRARY_READ in body["account"]["scopes"]
    assert {product["id"] for product in body["products"]} == {
        spec.id for spec in components.enabled_specs() if spec.id != components.BASE_COMPONENT}
    assert body["capabilities"] == capabilities.allowed(capabilities.offered(), set(body["account"]["scopes"]))
    assert {"search", "radio", "podcasts", "lyrics_read"} <= set(body["capabilities"])


def test_scopes_remove_the_capabilities_they_do_not_allow(client):
    user = _login_required()
    headers = _bearer(user["id"], [SCOPE_PLAYBACK_CONTROL])
    body = client.get("/api/session", headers=headers).get_json()
    assert body["account"]["scopes"] == [SCOPE_PLAYBACK_CONTROL]
    assert body["capabilities"] == ["remote"]
    assert client.get("/api/v1/sync", headers=headers).status_code == 403
    assert client.get("/api/v1/pages/home", headers=headers).status_code == 403
    assert client.get("/api/v1/lyrics/file:track-1", headers=headers).status_code == 403


def test_a_single_passwordless_account_reads_without_a_credential(client):
    """Off the trusted network, the station still answers its sole account's reads."""
    ensure_multiuser_layout()
    remote = {"REMOTE_ADDR": "8.8.8.8"}
    body = client.get("/api/session", environ_overrides=remote).get_json()
    assert body["requires_login"] is False
    assert body["account"]["scopes"] == [SCOPE_LIBRARY_READ]
    assert {"downloads", "listening_events"}.isdisjoint(body["capabilities"])
    assert "search" in body["capabilities"]
    assert client.get("/api/v1/sync", environ_overrides=remote).status_code == 200
    assert client.get("/api/v1/pages/home", environ_overrides=remote).status_code == 200


@pytest.mark.parametrize(("major", "verdict"), [(0, "ok"), (1, "ok"), (2, "update_engine")])
def test_the_verdict_for_each_major(major, verdict):
    assert contract_versions.verdict(major) == verdict


def test_an_app_older_than_the_window_is_told_to_update(monkeypatch):
    monkeypatch.setattr(contract_versions, "CURRENT_MAJOR", 3)
    monkeypatch.setattr(contract_versions, "SERVED_MAJORS", (2, 3))
    assert contract_versions.verdict(1) == "update_app"
    assert contract_versions.verdict(4) == "update_engine"


def test_the_window_is_the_current_and_the_previous_major():
    current = contract_versions.CURRENT_MAJOR
    assert contract_versions.SERVED_MAJORS == tuple(m for m in (current - 1, current) if m >= 0)


@pytest.mark.parametrize(("value", "major"), [(None, 0), ("", 0), (" 1 ", 1), ("x", None), ("-1", None),
                                              ("1.0", None), ("٣", None), ("99999", None)])
def test_the_header_is_a_small_whole_number(value, major):
    assert contract_versions.requested_major(value) == major


def test_any_route_refuses_a_major_it_does_not_serve_but_the_handshake_answers(client):
    ensure_multiuser_layout()
    refused = client.get("/api/health", headers={HEADER: "9"})
    assert refused.status_code == 400
    assert refused.get_json()["code"] == "contract_unsupported"
    assert refused.get_json()["verdict"] == "update_engine"
    assert client.get("/api/health", headers={HEADER: "nope"}).get_json()["code"] == "contract_invalid"
    assert client.get("/api/health", headers={HEADER: "1"}).status_code == 200
    answered = client.get("/api/session", headers={HEADER: "9"})
    assert answered.status_code == 200 and answered.get_json()["contract"]["verdict"] == "update_engine"


def test_versioned_paths_keep_working_without_a_header_when_v0_retires(client, monkeypatch):
    ensure_multiuser_layout()
    monkeypatch.setattr(contract_versions, "CURRENT_MAJOR", 2)
    monkeypatch.setattr(contract_versions, "SERVED_MAJORS", (1, 2))
    assert client.get("/api/v1/sync").status_code == 200
    assert client.get("/api/v1/media/item:does-not-exist").status_code == 404
    mismatch = client.get("/api/v1/sync", headers={HEADER: "2"})
    assert mismatch.status_code == 400 and mismatch.get_json()["code"] == "contract_mismatch"
    assert client.get("/api/car/home").get_json()["verdict"] == "update_app"


def test_every_declared_capability_is_in_the_vocabulary_and_every_word_is_declared():
    from shared.classic import register_classic_component
    from shared.main import register as register_main
    from scripts.contract.schema import registry

    register_main()
    register_classic_component()
    declared = [name for spec in components.list_registered_components() for name in spec.capabilities]
    vocabulary = registry().definition("session.Capability")[1]["enum"]
    assert len(declared) == len(set(declared))
    assert sorted(declared) == sorted(vocabulary)


def test_a_cross_origin_app_may_send_the_header(client):
    """Android's packaged bundle calls the engine from another origin."""
    preflight = client.options("/api/session", headers={
        "Origin": "https://localhost", "Access-Control-Request-Method": "GET",
        "Access-Control-Request-Headers": HEADER})
    assert HEADER.lower() in preflight.headers.get("Access-Control-Allow-Headers", "").lower()


def test_listening_events_use_the_credential_account_and_current_learning_setting(client, monkeypatch):
    from scripts.contract.schema import validate_definition
    from shared.database import user_db
    from shared.identity.user_context import user_context
    from shared.main.listening.discovery_intelligence import save_discovery_settings

    owner = ensure_multiuser_layout()["user_id"]
    set_password(owner, "hunter22")
    ana = create_user("ana", password="secret123")["id"]
    ana_headers = _bearer(ana, [SCOPE_LIBRARY_READ])
    owner_headers = _bearer(owner, [SCOPE_LIBRARY_READ])
    notified = []
    monkeypatch.setattr(
        "shared.main.listening.discovery_feed.notify_discovery_signal",
        lambda **kwargs: notified.append(kwargs),
    )
    path = "/api/v1/session/listening-events"
    request = {
        "account_id": ana,
        "event": "music_generated_completed",
        "payload": {
            "media_type": "music_track", "track_id": "file-autoplay-42", "title": "Green Onions",
            "artist": "Booker T. & the M.G.'s", "source": "autoplay", "play_session_id": uuid.uuid4().hex,
            "listened_sec": 175, "duration_sec": 180, "youtube_id": "0oox9bJaGJ8",
        },
    }
    validate_definition("session.ListeningEventRequest", request)

    assert "listening_events" in client.get("/api/session", headers=ana_headers).get_json()["capabilities"]
    assert client.post(path, json=request).status_code == 401
    assert client.post(path, json=request, headers=owner_headers).status_code == 403
    no_library = _bearer(ana, [SCOPE_PLAYBACK_CONTROL])
    assert client.post(path, json=request, headers=no_library).status_code == 403

    with user_context(ana):
        save_discovery_settings({"learning_enabled": False})
    response = client.post(path, json=request, headers=ana_headers)
    assert response.status_code == 200 and response.get_json() == {"recorded": False}
    with user_context(ana):
        assert not user_db().get_discovery_events()
        save_discovery_settings({"learning_enabled": True})
    assert not notified

    invalid = {**request, "payload": {**request["payload"], "listened_sec": True}}
    assert client.post(path, json=invalid, headers=ana_headers).status_code == 400
    response = client.post(path, json=request, headers=ana_headers)
    assert response.status_code == 200 and response.get_json() == {"recorded": True}
    validate_definition("session.ListeningEventReceipt", response.get_json())

    v0 = client.post("/api/discovery/events", json={
        "event": "music_search_played", "payload": {"title": "Search selection", "artist": "Artist"},
    }, headers=owner_headers)
    assert v0.status_code == 200 and v0.get_json() == {"recorded": True, "status": "recorded"}
    assert notified == [{"always_refresh": False}] * 2
    with user_context(ana):
        event, = user_db().get_discovery_events()
        assert event["event"] == "music_generated_completed"
        assert event["identity"] == "music:youtube:0oox9bjagj8"
    with user_context(owner):
        event, = user_db().get_discovery_events()
        assert event["event"] == "music_search_played"
