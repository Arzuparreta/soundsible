"""
Caching contract for the assets the player fetches by the hundred.

Artwork is the one served asset whose request count scales with the size of the
library: one row of a list is one cover. Served with no freshness at all, every
scroll back through a library is a revalidation round trip per row — invisible
on localhost, a stall on a phone reaching a home server over Tailscale.

The service worker file is the mirror image: it must *never* be reusable
without asking, because a cached worker is one that can no longer be replaced.
"""

import gzip
import json
import os
from pathlib import Path
from unittest.mock import patch

import pytest

from shared.api import app
from shared.api.routes.playback import COVER_CACHE_SEC
from shared.runtime import configure_runtime, runtime_with_overrides

_REPO_ROOT = Path(__file__).resolve().parent.parent
_MANIFEST_PATHS = (
    _REPO_ROOT / "ui_web" / "public" / "manifest.webmanifest",
    _REPO_ROOT / "ui_web" / "public" / "classic-manifest.webmanifest",
)
_HASHED_ASSET_FILES = (
    "index-abc123.js",
    "index-abc123.css",
    "font-abc123.woff",
    "font-abc123.woff2",
    "font-abc123.ttf",
    "index-abc123.js.map",
    "mark-abc123.svg",
    "icon-abc123.png",
    "favicon-abc123.ico",
    "Bundle-ABC123.JS",
)


def _install_ui_dist(tmp_path, isolated_runtime, files):
    """Point `/player/` at a minimal temporary dist containing `files`."""
    dist = tmp_path / "ui-dist"
    dist.mkdir()
    (dist / "index.html").write_text("<!doctype html>", encoding="utf-8")
    for rel_path, content in files.items():
        target = dist / rel_path
        target.parent.mkdir(parents=True, exist_ok=True)
        if isinstance(content, bytes):
            target.write_bytes(content)
        else:
            target.write_text(content, encoding="utf-8")
    configure_runtime(runtime_with_overrides(base=isolated_runtime, ui_dist=dist))
    return dist


@pytest.fixture
def client():
    return app.test_client()


def _cover_response(client, cover_path, *, known=True):
    """GET a track cover, with the library stubbed to hand back `cover_path`.

    `known=False` stands for an id the engine has no row for — a song saved
    but never downloaded, say.
    """

    class _Track:
        id = "track-1"

    class _Lib:
        def get_cover_url(self, track):
            return cover_path

    with patch(
        "shared.api.routes.playback._get_api",
        return_value={
            "get_library": lambda: _Lib(),
            "get_track_by_id": lambda lib, track_id: _Track() if known else None,
            "is_trusted_network": lambda addr: True,
            "is_safe_path": lambda path, is_trusted=False: True,
            "WEB_UI_PATH": os.path.join(os.path.dirname(os.path.dirname(__file__)), "ui_web"),
        },
    ):
        return client.get("/api/static/cover/track-1")


def test_cover_is_cacheable_and_revalidates(client, tmp_path):
    cover = tmp_path / "cover.jpg"
    from PIL import Image
    Image.new("RGB", (32, 32), "red").save(cover)

    response = _cover_response(client, str(cover))

    assert response.status_code == 200
    cache_control = response.headers["Cache-Control"]
    assert "no-cache" in cache_control
    # Artwork belongs to one person's library: shared caches must not hold it.
    assert "private" in cache_control
    # The window can be long: a cover edited on another device no longer
    # relies on it expiring to show up elsewhere — `library_updated`'s
    # `cover_changed` flag busts every other connected client immediately.
    # This just bounds staleness for a client that missed that event.
    assert COVER_CACHE_SEC >= 3600
    # `conditional=True` is what keeps the eventual recheck a cheap 304.
    assert response.headers.get("ETag")


def test_cover_placeholder_is_cacheable(client, tmp_path):
    """The answer for every track with no artwork, so it is worth pinning."""
    response = _cover_response(client, str(tmp_path / "missing.jpg"))

    assert response.status_code == 200
    cache_control = response.headers["Cache-Control"]
    assert "max-age=" in cache_control
    assert "private" in cache_control
    assert "no-cache" in cache_control


def test_unknown_track_gets_a_placeholder_image_not_a_404(client, tmp_path):
    """An <img> asking about an id we have no row for still deserves an image.

    A song saved but never downloaded lives in the saved snapshot, not the
    library, so anything building a cover URL from a bare id lands here.
    """
    response = _cover_response(client, str(tmp_path / "missing.jpg"), known=False)

    assert response.status_code == 200
    assert response.mimetype == "image/png"
    cache_control = response.headers["Cache-Control"]
    # Short and private, unlike the placeholder for a track we do know: this id
    # can become a real cover at any moment (that song finishes downloading)
    # without its URL changing, so the stand-in must not outlive it by a day.
    assert "private" in cache_control
    assert "max-age=86400" not in cache_control


def test_service_worker_is_never_stored(client, tmp_path, isolated_runtime):
    # This contract must not depend on a previous UI build having left
    # ui_web/dist behind. Point the route at the smallest valid built bundle.
    _install_ui_dist(tmp_path, isolated_runtime, {"sw.js": "// service worker fixture"})

    response = client.get("/player/sw.js")

    assert response.status_code == 200
    # A cached service worker cannot be replaced, and would go on serving an
    # old shell long after the app moved on.
    assert response.headers["Cache-Control"] == "no-store"
    assert response.headers["Service-Worker-Allowed"] == "/player/"


@pytest.mark.parametrize("filename", _HASHED_ASSET_FILES)
def test_hashed_assets_stay_pinned(client, tmp_path, isolated_runtime, filename):
    """Content-hashed builds can be pinned forever across every asset type."""
    _install_ui_dist(
        tmp_path,
        isolated_runtime,
        {f"assets/{filename}": b"asset-fixture"},
    )

    response = client.get(f"/player/assets/{filename}")

    assert response.status_code == 200
    # Exact match catches `setdefault` leaving Flask's default `no-cache` behind.
    assert response.headers["Cache-Control"] == "public, max-age=31536000, immutable"


def test_compressed_and_conditional_hashed_assets_stay_pinned(client, tmp_path, isolated_runtime):
    """Precompressed bundles and 304 revalidations keep the immutable policy."""
    body = b"console.log('soundsible');\n" * 20
    _install_ui_dist(
        tmp_path,
        isolated_runtime,
        {
            "assets/index-abc123.js": body,
            "assets/index-abc123.js.gz": gzip.compress(body),
        },
    )

    response = client.get(
        "/player/assets/index-abc123.js",
        headers={"Accept-Encoding": "gzip"},
    )

    assert response.status_code == 200
    assert response.headers["Content-Encoding"] == "gzip"
    assert "Accept-Encoding" in response.vary
    assert response.headers["Cache-Control"] == "public, max-age=31536000, immutable"
    etag = response.headers.get("ETag")
    assert etag

    revalidated = client.get(
        "/player/assets/index-abc123.js",
        headers={"Accept-Encoding": "gzip", "If-None-Match": etag},
    )

    assert revalidated.status_code == 304
    assert revalidated.data == b""
    assert revalidated.headers["Cache-Control"] == "public, max-age=31536000, immutable"


def test_manifest_icons_revalidate_instead_of_pinning(client, tmp_path, isolated_runtime):
    """Stable install icon names referenced by the manifests must never pin."""
    icon_urls = sorted(
        {
            icon["src"]
            for manifest_path in _MANIFEST_PATHS
            for icon in json.loads(manifest_path.read_text(encoding="utf-8"))["icons"]
        }
    )
    assert icon_urls
    assert all(url.startswith("/player/icons/") for url in icon_urls), icon_urls

    # Populate a temporary dist with every referenced icon (both PNG and SVG).
    _install_ui_dist(
        tmp_path,
        isolated_runtime,
        {
            url.removeprefix("/player/"): (
                "<svg xmlns='http://www.w3.org/2000/svg'/>"
                if url.endswith(".svg")
                else b"\x89PNG\r\n\x1a\n"
            )
            for url in icon_urls
        },
    )

    for url in icon_urls:
        response = client.get(url)
        assert response.status_code == 200, url
        assert response.headers["Cache-Control"] == "public, max-age=86400", url


def test_player_html_and_manifest_headers(client, tmp_path, isolated_runtime):
    """Un-hashed HTML entries never cache; manifests revalidate hourly."""
    _install_ui_dist(
        tmp_path,
        isolated_runtime,
        {
            "offline.html": "<!doctype html><title>Offline</title>",
            "manifest.webmanifest": json.dumps({"name": "Soundsible"}),
        },
    )

    entry = client.get("/player/")
    assert entry.status_code == 200
    assert entry.headers["Cache-Control"] == "no-store"

    html = client.get("/player/offline.html")
    assert html.status_code == 200
    assert html.headers["Cache-Control"] == "no-store"

    manifest = client.get("/player/manifest.webmanifest")
    assert manifest.status_code == 200
    assert manifest.mimetype == "application/manifest+json"
    assert manifest.headers["Cache-Control"] == "public, max-age=3600"


def test_desktop_entry_with_owner_token_is_never_stored(client, tmp_path, isolated_runtime):
    """The desktop entry embeds the owner token, so it must never be cached."""
    token = "desktop-owner-token-fixture"
    token_file = tmp_path / "owner-token"
    token_file.write_text(token, encoding="utf-8")
    dist = _install_ui_dist(
        tmp_path,
        isolated_runtime,
        {"index.html": "<!doctype html><html><head></head><body></body></html>"},
    )
    configure_runtime(
        runtime_with_overrides(base=isolated_runtime, ui_dist=dist, owner_token_file=token_file)
    )

    desktop = client.get("/player/desktop/")
    assert desktop.status_code == 200
    assert token in desktop.get_data(as_text=True)
    assert desktop.headers["Cache-Control"] == "no-store"

    web = client.get("/player/")
    assert web.status_code == 200
    assert token not in web.get_data(as_text=True)
    assert web.headers["Cache-Control"] == "no-store"
