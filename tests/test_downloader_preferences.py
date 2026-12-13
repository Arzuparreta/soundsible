"""The iOS downloader preferences share the web's station configuration."""

import hashlib
import os
import uuid

import pytest

from scripts.api_contract import validate_response
from shared.acquisition import download_pump
from shared.api import app
from shared.database import instance_db
from shared.downloader import settings
from shared.downloader.config import QUALITY_PROFILES
from shared.identity.hardening import SCOPE_DOWNLOADER_CONFIG, _rate_limiter
from shared.identity.multiuser_migration import ensure_multiuser_layout
from shared.identity.users import create_user, set_password

PREFERENCES = "/api/v1/downloads/preferences"
LEGACY_CONFIG = "/api/downloader/config"


def _paired(user_id, *scopes):
    token = uuid.uuid4().hex
    instance_db().create_auth_token(
        uuid.uuid4().hex, hashlib.sha256(token.encode()).hexdigest(),
        name="Phone", kind="paired_device", scopes=["library:read", *scopes], user_id=user_id,
    )
    return {"Authorization": f"Bearer {token}"}


@pytest.fixture
def station(monkeypatch, tmp_path):
    _rate_limiter._events.clear()
    admin = ensure_multiuser_layout()["user_id"]
    set_password(admin, "admin-password")
    member = create_user("listener", password="listener-password")["id"]
    monkeypatch.setattr(settings, "settings_path", lambda: tmp_path / "downloader.env")
    monkeypatch.setattr(settings, "_LEGACY_PATH", tmp_path / "missing.env")
    monkeypatch.setattr(download_pump, "downloader_service", object())
    for key in settings.PREFERENCE_KEYS.values():
        monkeypatch.setenv(key, "")

    with app.test_client() as client:
        yield client, admin, member
    _rate_limiter._events.clear()


def test_station_preferences_share_settings_and_runtime_with_web(station, monkeypatch):
    client, admin, _ = station
    phone = _paired(admin, SCOPE_DOWNLOADER_CONFIG)
    web = _paired(admin, "admin:instance")
    monkeypatch.setattr(download_pump, "get_downloader", lambda **kwargs: None)
    settings.write_settings({
        "OUTPUT_DIR": "/station/music", "R2_ACCESS_KEY_ID": "sensitive-access-key",
        "DEFAULT_QUALITY": "standard",
    })
    keys = ("quality", "auto_update_ytdlp", "auto_update_curl_cffi")

    response = client.get(PREFERENCES, headers=phone)
    assert response.status_code == 200 and response.headers["Cache-Control"] == "no-store"
    assert response.get_json() == dict(zip(keys, ("low", False, False)))
    assert client.post(LEGACY_CONFIG, headers=phone, json={"quality": "normal"}).status_code == 403

    assert client.post(LEGACY_CONFIG, headers=web, json={"quality": "normal", "auto_update_ytdlp": "1"}).status_code == 200
    assert client.get(PREFERENCES, headers=phone).get_json() == dict(zip(keys, ("normal", True, False)))

    download_pump.downloader_service = object()
    update = {"quality": "high", "auto_update_curl_cffi": True}
    validate_response("downloader_preferences.DownloaderPreferencesUpdate", update)
    response = client.post(PREFERENCES, headers=phone, json=update)
    assert response.status_code == 200 and response.headers["Cache-Control"] == "no-store"
    confirmed = response.get_json()
    assert confirmed == dict(zip(keys, ("high", True, True)))
    assert download_pump.downloader_service is None
    assert settings.read_settings()["OUTPUT_DIR"] == "/station/music"
    assert settings.read_settings()["R2_ACCESS_KEY_ID"] == "sensitive-access-key"
    assert os.environ["CURL_CFFI_AUTO_UPDATE"] == "true"
    legacy = client.get(LEGACY_CONFIG, headers=web).get_json()
    assert {key: legacy[key] for key in keys} == confirmed
    assert [QUALITY_PROFILES[quality]["bitrate"] for quality in ("low", "normal", "high")] == [128, 192, 320]


def test_station_preferences_capability_and_routes_require_admin_authorization(station):
    client, admin, member = station
    for headers in (
        _paired(member, "admin:config", "download:add"),
        _paired(member, SCOPE_DOWNLOADER_CONFIG),
        _paired(admin),
    ):
        assert "downloader_preferences" not in client.get("/api/session", headers=headers).get_json()["capabilities"]
        assert client.get(PREFERENCES, headers=headers).status_code == 403
        assert client.post(PREFERENCES, headers=headers, json={"quality": "normal"}).status_code == 403
    for scope in (SCOPE_DOWNLOADER_CONFIG, "admin:instance"):
        headers = _paired(admin, scope)
        assert "downloader_preferences" in client.get("/api/session", headers=headers).get_json()["capabilities"]
        assert client.get(PREFERENCES, headers=headers).status_code == 200
        assert client.post(PREFERENCES, headers=headers, json={"quality": "low"}).status_code == 200


def test_invalid_preference_updates_do_not_change_settings(station):
    client, admin, _ = station
    headers = _paired(admin, SCOPE_DOWNLOADER_CONFIG)
    for payload in (
        [], {}, {"quality": None}, {"quality": "ultra"}, {"auto_update_ytdlp": 1},
        {"quality": "low", "auto_update_curl_cffi": "false"}, {"output_dir": "/somewhere"},
    ):
        response = client.post(PREFERENCES, headers=headers, json=payload)
        assert response.status_code == 400
        assert response.get_json()["code"] == "invalid_downloader_preferences"
        assert settings.read_settings() == {}


def test_failed_preference_write_preserves_previous_settings(station, monkeypatch):
    import dotenv

    client, admin, _ = station
    headers = _paired(admin, SCOPE_DOWNLOADER_CONFIG)
    settings.write_settings({"DEFAULT_QUALITY": "low", "YTDLP_AUTO_UPDATE": "false"})
    set_key = dotenv.set_key

    def fail_second_key(path, key, value):
        if key == "YTDLP_AUTO_UPDATE":
            raise OSError("Settings storage unavailable")
        return set_key(path, key, value)

    monkeypatch.setattr(dotenv, "set_key", fail_second_key)
    response = client.post(PREFERENCES, headers=headers, json={"quality": "high", "auto_update_ytdlp": True})
    assert response.status_code == 500
    assert settings.read_settings() == {"DEFAULT_QUALITY": "low", "YTDLP_AUTO_UPDATE": "false"}
    assert "high" not in settings.settings_path().read_text()
