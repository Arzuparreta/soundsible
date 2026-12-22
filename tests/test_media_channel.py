"""The media channel and the device media key (E4)."""

import io
import logging

import pytest

from shared.identity import media_keys
from shared.media import media_paths
from shared import product_hooks
from shared.api import app as api_app
from shared.database import instance_db
from shared.identity.hardening import _rate_limiter
from shared.collection.models import Track
from shared.identity.multiuser_migration import ensure_multiuser_layout
from shared.identity.user_context import user_context
from shared.collection.user_cores import get_user_core, reset_user_cores
from shared.identity.users import create_user, set_password


@pytest.fixture
def client():
    _rate_limiter._events.clear()
    reset_user_cores()
    yield api_app.test_client()
    _rate_limiter._events.clear()


@pytest.fixture
def ana(client, tmp_path, monkeypatch):
    """A login-required engine, Ana signed in on `client`, one downloaded song in her library."""
    summary = ensure_multiuser_layout()
    set_password(summary["user_id"], "hunter22")
    user = create_user("ana", password="secret123")
    assert client.post("/api/auth/login", json={"username": "ana", "password": "secret123"}).status_code == 200

    audio = tmp_path / "tracks" / "song.mp3"
    audio.parent.mkdir(parents=True)
    audio.write_bytes(b"ID3" + bytes(range(256)) * 16)
    monkeypatch.setattr("shared.app_config.get_output_dir", lambda: str(tmp_path))
    monkeypatch.setattr("shared.identity.security.is_safe_path", lambda *a, **k: True)
    with user_context(user["id"]):
        library = get_user_core(user["id"]).library
        library.metadata.add_track(Track(
            id="song", title="Song", artist="Artist", album="Album", duration=100, file_hash="song",
            original_filename="song.mp3", file_size=audio.stat().st_size, bitrate=320, format="mp3"))
    return user


def _key(client):
    response = client.post("/api/v1/session/media-key")
    assert response.status_code == 200, response.get_json()
    return response.get_json()["key"]


def _session_id(user_id):
    return instance_db().list_auth_tokens(kind="session", user_id=user_id)[0]["id"]


def test_a_player_without_cookies_streams_with_the_key_alone(client, ana):
    key = _key(client)
    assert key.startswith(media_keys.PREFIX)

    stranger = api_app.test_client()
    whole = stranger.get(f"/api/v1/media/item:song?key={key}")
    assert whole.status_code == 200 and whole.data.startswith(b"ID3")
    assert whole.headers["Referrer-Policy"] == "no-referrer"
    part = stranger.get(f"/api/v1/media/item:song?key={key}", headers={"Range": "bytes=3-6"})
    assert part.status_code == 206 and part.data == bytes(range(4))
    assert stranger.get("/api/v1/media/item:song").status_code == 401
    exact = stranger.get(f"/api/v1/media/file:song?key={key}", headers={"Range": "bytes=3-6"})
    assert exact.status_code == 206 and exact.data == bytes(range(4))


def test_the_key_opens_nothing_but_media(client, ana):
    key = _key(client)
    stranger = api_app.test_client()
    assert stranger.get(f"/api/library?key={key}").status_code == 401
    assert stranger.get("/api/library", headers={"Authorization": f"Bearer {key}"}).status_code == 401
    assert stranger.post(f"/api/v1/session/media-key?key={key}").status_code == 401
    assert stranger.get(f"/api/session?key={key}").get_json()["account"] is None


def test_the_key_dies_with_its_device_and_with_the_next_key(client, ana):
    first = _key(client)
    second = _key(client)
    stranger = api_app.test_client()
    assert stranger.get(f"/api/v1/media/item:song?key={first}").status_code == 401
    assert stranger.get(f"/api/v1/media/item:song?key={second}").status_code == 200

    instance_db().revoke_auth_token(_session_id(ana["id"]))
    assert stranger.get(f"/api/v1/media/item:song?key={second}").status_code == 401


def test_only_a_signed_in_device_gets_a_key(client):
    summary = ensure_multiuser_layout()
    set_password(summary["user_id"], "hunter22")
    create_user("ana", password="secret123")
    assert client.post("/api/v1/session/media-key").status_code == 401


@pytest.mark.parametrize("ref", ["item:missing", "nope:x", "item", "playlist:none", "episode:abc", "catalog_track:abc"])
def test_what_does_not_resolve_is_a_404(client, ana, ref):
    response = client.get(f"/api/v1/media/{ref}")
    assert response.status_code == 404 and response.get_json()["code"] == "media_not_found"


def test_a_saved_song_that_is_not_downloaded_plays_its_preview(client, ana, monkeypatch):
    from shared.collection.items import Collection

    opened = []
    monkeypatch.setattr(Collection, "keys_of", lambda self, item_id: ["isrc:X", "yt:dQw4w9WgXcQ"])
    monkeypatch.setattr("shared.api.routes.playback.preview_stream_proxy", lambda video: opened.append(video) or "audio")
    assert client.get("/api/v1/media/item:saved-only").data == b"audio"
    assert opened == ["dQw4w9WgXcQ"]


def test_an_item_whose_file_was_replaced_plays_its_new_file(client, ana, monkeypatch):
    # Replacing a file (`id_replacements`) gives the file a new id and keeps
    # the item's: the item is found through the collection, not as a track id.
    from shared.collection.items import Collection

    monkeypatch.setattr(Collection, "files_of", lambda self, item_id: ["song"] if item_id == "kept-item" else [])
    assert client.get("/api/v1/media/item:kept-item").data.startswith(b"ID3")


def test_a_radio_preview_plays_from_its_catalog_ref(client, ana, monkeypatch):
    opened = []
    monkeypatch.setattr("shared.api.routes.playback.preview_stream_proxy", lambda video: opened.append(video) or "audio")
    ref = media_paths.catalog_track_ref("dQw4w9WgXcQ")
    assert client.get(media_paths.audio_path(ref)).status_code == 200
    assert opened == ["dQw4w9WgXcQ"]


def test_an_episode_ref_plays_long_after_it_was_listed_and_cannot_be_forged(client, ana, monkeypatch):
    from shared.main.routes import podcasts
    from shared.refs import Ref, opaque

    opened = []
    monkeypatch.setattr(podcasts, "stream_enclosure", lambda url: opened.append(url) or "audio")
    from shared.main.refs import episode_ref

    url = "https://feeds.example/episode-1.mp3"
    ref = episode_ref(url)
    assert ref == episode_ref(url)
    assert client.get(media_paths.audio_path(ref)).status_code == 200
    assert opened == [url]

    forged = Ref("episode", opaque(1, "http://169.254.169.254/latest", "0" * 32))
    assert client.get(media_paths.audio_path(forged)).status_code == 404
    assert opened == [url]


def test_a_signed_remote_picture_is_drawn_and_an_unsigned_one_is_not(client, ana, monkeypatch):
    from shared.main.routes import podcasts
    from shared.refs import opaque

    drawn = []
    monkeypatch.setattr(podcasts, "draw_remote_artwork", lambda url: drawn.append(url) or "jpeg")
    assert client.get(media_paths.image_path("https://img.example/a.jpg")).status_code == 200
    assert drawn == ["https://img.example/a.jpg"]
    assert client.get(f"{media_paths.PREFIX}image/{opaque(1, 'https://evil.example', 'f' * 32)}").status_code == 404


def test_a_playlist_ref_draws_its_cover(client, ana, monkeypatch):
    drawn = []
    monkeypatch.setattr("shared.api.routes.playback.get_track_cover", lambda track_id: drawn.append(track_id) or "jpeg")
    assert client.post("/api/library/playlists", json={"name": "Road"}).status_code == 200
    assert client.post("/api/library/playlists/Road/tracks", json={"track_id": "song"}).status_code == 200
    playlist_id = client.get("/api/library").get_json()["settings"]["playlist_ids"]["Road"]
    assert client.get(f"/api/v1/media/playlist:{playlist_id}/artwork").status_code == 200
    assert drawn == ["song"]


def test_a_signature_from_one_purpose_does_not_verify_another():
    ident = media_paths.signed_id("image", "https://x.example/a")
    assert media_paths.signed_value("image", ident) == "https://x.example/a"
    assert media_paths.signed_value("episode", ident) is None


def test_no_log_line_keeps_a_media_key():
    from shared.logging_setup import redact_handlers

    key = media_keys.PREFIX + "A" * 43
    stream = io.StringIO()
    logger = logging.getLogger("test.media_key_redaction")
    logger.propagate = False
    handler = logging.StreamHandler(stream)
    handler.setFormatter(logging.Formatter("%(message)s"))
    logger.addHandler(handler)
    redact_handlers(logger)
    try:
        logger.warning("GET /api/v1/media/item:x?key=%s failed", key)
        try:
            raise RuntimeError(f"boom {key}")
        except RuntimeError:
            logger.exception("crash")
    finally:
        logger.removeHandler(handler)
    assert key not in stream.getvalue()
    assert media_keys.PREFIX + "[redacted]" in stream.getvalue()


def test_no_telemetry_line_keeps_a_media_key(monkeypatch):
    from shared import telemetry

    lines = []

    class Writer:
        def emit_line(self, category, line):
            lines.append(line)

    monkeypatch.setattr(telemetry, "is_telemetry_enabled", lambda: True)
    monkeypatch.setattr(telemetry, "_writer_for", lambda category: Writer())
    key = media_keys.PREFIX + "B" * 43
    telemetry.emit("play_timing", {"failure_reason": f"http://x/api/v1/media/item:y?key={key}"})
    assert lines and key not in lines[0]


def test_every_kind_the_base_resolves_is_a_known_kind():
    from shared.refs import kinds

    for kind in ("item", "album", "playlist", "catalog_track"):
        assert kind in kinds() and product_hooks.media_artwork(kind)
    assert product_hooks.media_audio("item") and product_hooks.media_audio("catalog_track")


@pytest.mark.parametrize("reason, plays", [("isrc_match", True), ("other_version", False), ("ambiguous_recording", False)])
def test_a_described_recording_is_matched_when_opened_and_never_to_another_version(client, ana, monkeypatch, reason, plays):
    asked, opened = [], []

    def resolve(get_downloader, artist, title, duration, external_ids=None, **kwargs):
        asked.append((artist, title, duration, external_ids))
        return {"id": "dQw4w9WgXcQ", "confidence_reason": reason}, []

    monkeypatch.setattr("shared.catalog_resolution.resolve_candidates", resolve)
    monkeypatch.setattr("shared.api.routes.playback.preview_stream_proxy", lambda video: opened.append(video) or "audio")
    ref = media_paths.catalog_recording_ref("Song", "Artist", 201.6, {"isrc": "GBX", "deezer_id": ""})

    response = client.get(media_paths.audio_path(ref))

    assert asked == [("Artist", "Song", 201, {"isrc": "GBX"})]
    assert (response.status_code == 200) is plays and opened == (["dQw4w9WgXcQ"] if plays else [])


def test_a_signed_picture_is_kept_by_the_browser_and_a_missing_one_is_not(client, ana, monkeypatch):
    from flask import make_response

    status = [200]
    monkeypatch.setattr(product_hooks, "_media_image", lambda url: make_response(url, status[0]))
    path = media_paths.image_path("https://cdn.example.com/a.jpg")
    found = client.get(path)
    assert found.data == b"https://cdn.example.com/a.jpg"
    assert found.headers["Cache-Control"] == "private, max-age=2592000, immutable"
    status[0] = 404
    assert client.get(path).headers["Cache-Control"] == "private, no-store"
    assert client.get(path[:-2] + "AA").status_code == 404
