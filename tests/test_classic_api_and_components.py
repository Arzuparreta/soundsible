"""Tests for `/api/components/*`, `/classic/*`, `/api/classic/*`, C13 dist freshness, and C0 fixture."""

from __future__ import annotations

import hashlib
import os
from pathlib import Path

from scripts.classic_corpus_eval import main as eval_main, run_fixture_eval
import shared.api as api_mod
from shared.classic import catalogue, library
from shared.components import (
    CLASSIC_COMPONENT,
    bootstrap_components_from_env,
    parse_component_manifest,
    verify_component_sha256,
)
from shared.ensure_ui_dist import ensure_ui_dist, ui_dist_is_stale
from shared.runtime import RuntimeConfig, configure_runtime, reset_runtime
from shared.identity.users import ROLE_ADMIN, ROLE_MEMBER, create_user


def _touch(path: Path, content: str = "x", *, mtime: float = 100.0) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(content, encoding="utf-8")
    os.utime(path, (mtime, mtime))


def _configure_with_dist(tmp_path: Path, dist_dir: Path | None) -> RuntimeConfig:
    rt = RuntimeConfig(
        host="127.0.0.1",
        port=5005,
        config_dir=(tmp_path / "cfg").resolve(),
        data_dir=(tmp_path / "data").resolve(),
        cache_dir=(tmp_path / "cache").resolve(),
        log_dir=(tmp_path / "logs").resolve(),
        music_dir=(tmp_path / "music").resolve(),
        ui_dist=dist_dir,
        owner_token_file=None,
        lan_enabled=False,
        advanced_mode=True,
    )
    for d in (rt.config_dir, rt.data_dir, rt.cache_dir, rt.log_dir, rt.music_dir):
        d.mkdir(parents=True, exist_ok=True)
    configure_runtime(rt)
    return rt


def test_component_manifest_and_sha256_verification(tmp_path: Path):
    artifact = tmp_path / "soundsible-classic-1.0.0.tar.gz"
    artifact.write_bytes(b"classic-wheel-payload")
    digest = hashlib.sha256(artifact.read_bytes()).hexdigest()

    manifest = parse_component_manifest({
        "version": "1.0.0",
        "components": {
            CLASSIC_COMPONENT: {
                "filename": "soundsible-classic-1.0.0.tar.gz",
                "sha256": digest,
            }
        },
    })
    assert manifest[CLASSIC_COMPONENT]["sha256"] == digest
    assert verify_component_sha256(artifact, manifest[CLASSIC_COMPONENT]["sha256"]) is True
    assert verify_component_sha256(artifact, "0" * 64) is False


def test_ensure_ui_dist_checks_classic_html_when_present(tmp_path: Path, monkeypatch):
    ui_web = tmp_path / "ui_web"
    _touch(ui_web / "index.html", mtime=100)
    _touch(ui_web / "classic.html", mtime=100)
    _touch(ui_web / "dist" / "index.html", mtime=200)
    assert ui_dist_is_stale(ui_web) is True

    _touch(ui_web / "dist" / "classic.html", mtime=200)
    assert ui_dist_is_stale(ui_web) is False

    monkeypatch.setenv("SOUNDSIBLE_SKIP_UI_BUILD", "1")
    assert ensure_ui_dist(ui_web=ui_web) is True


def test_classic_web_entry_routes_and_component_lifecycle(tmp_path: Path, monkeypatch):
    reset_runtime()
    dist_dir = (tmp_path / "dist").resolve()
    _touch(dist_dir / "index.html", "<html>player</html>")
    _touch(dist_dir / "classic.html", "<html>classic</html>")
    _touch(dist_dir / "classic-manifest.webmanifest", '{"id":"/classic/"}')
    _touch(dist_dir / "classic-sw.js", "console.log('sw');")
    rt = _configure_with_dist(tmp_path, dist_dir)
    monkeypatch.setenv("SOUNDSIBLE_SKIP_UI_BUILD", "1")
    bootstrap_components_from_env(rt.config_dir, {"SOUNDSIBLE_COMPONENTS": "base,main"})

    create_user("owner", password="secret123", role=ROLE_ADMIN)
    create_user("member", password="secret123", role=ROLE_MEMBER)

    api_mod.app.config["TESTING"] = True
    with api_mod.app.test_client() as client:
        # Uninstalled Classic returns 503 for /classic/ and /api/classic/*
        assert client.post("/api/auth/login", json={"username": "member", "password": "secret123"}).status_code == 200
        assert client.get("/classic").status_code == 308
        assert client.get("/classic/").status_code == 503
        disabled_api = client.get("/api/classic/home")
        assert disabled_api.status_code == 503
        assert disabled_api.get_json()["code"] == "component_not_installed"

        # Non-admin cannot install components
        assert client.post(f"/api/components/{CLASSIC_COMPONENT}/install").status_code == 403

        # Admin installs Classic
        assert client.post("/api/auth/login", json={"username": "owner", "password": "secret123"}).status_code == 200
        installed = client.post(f"/api/components/{CLASSIC_COMPONENT}/install")
        assert installed.status_code == 200
        assert installed.get_json()["status"] == "installed"

        # Entry HTML, manifest, SW headers
        page = client.get("/classic/")
        assert page.status_code == 200
        assert "<html>classic</html>" in page.get_data(as_text=True)
        assert "no-store" in page.headers.get("Cache-Control", "")

        manifest = client.get("/classic/manifest.webmanifest")
        assert manifest.status_code == 200

        sw = client.get("/classic/sw.js")
        assert sw.status_code == 200
        assert sw.headers.get("Service-Worker-Allowed") == "/classic/"

        # C14 link hidden until account owns Classic data, then shown
        comp_before = client.get("/api/components").get_json()
        assert comp_before["links"]["classic"] is None

        # Hit Classic API end to end
        home = client.get("/api/classic/home").get_json()
        assert len(home["essential_works"]) >= 1
        assert home["periods"] and home["composers"]
        search = client.get("/api/classic/search?q=Op.%2067").get_json()
        assert any(w["id"] == "work:beethoven-symphony-5" for w in search["works"])

        # Save work in Classic -> now C14 link is enabled for this account
        work_resp = client.get("/api/classic/works/work:beethoven-symphony-5").get_json()
        save_resp = client.post("/api/classic/library/save", json={"kind": "work", "item": work_resp})
        assert save_resp.status_code == 200
        comp_after = client.get("/api/components").get_json()
        assert comp_after["links"]["classic"] == "/classic/"

        # Uninstall keeps data; delete data requires explicit confirm=true
        assert client.post(f"/api/components/{CLASSIC_COMPONENT}/uninstall").status_code == 200
        assert client.delete(f"/api/components/{CLASSIC_COMPONENT}/data", json={}).status_code == 400
        deleted = client.delete(f"/api/components/{CLASSIC_COMPONENT}/data", json={"confirm": True})
        assert deleted.status_code == 200
        assert deleted.get_json()["links"]["classic"] is None

    catalogue.close_catalogue_store()
    library.close_classic_library_stores()


def test_classic_api_interpretations_resolver_library_and_radio(tmp_path: Path, monkeypatch):
    dist_dir = (tmp_path / "dist").resolve()
    _touch(dist_dir / "index.html", "<html>player</html>")
    _touch(dist_dir / "classic.html", "<html>classic</html>")
    rt = _configure_with_dist(tmp_path, dist_dir)
    monkeypatch.setenv("SOUNDSIBLE_SKIP_UI_BUILD", "1")
    bootstrap_components_from_env(rt.config_dir, {"SOUNDSIBLE_COMPONENTS": "base,main,classic"})

    cat = catalogue.get_catalogue_store()
    b5 = cat.get_work("work:beethoven-symphony-5", lang="en")
    assert b5 is not None
    rec = {
        "id": "rec:test-b5",
        "work_id": b5["id"],
        "performers": [{"id": "perf:kleiber", "name": "Carlos Kleiber", "role": "conductor"}],
        "performers_summary": "Carlos Kleiber",
        "year": 1975,
        "label": "DG",
        "completeness": "complete",
        "is_excerpt": False,
        "is_compilation": False,
        "matched_count": 4,
        "total_movements": 4,
        "missing_movements": [],
        "primary_release": {
            "id": "rel-1",
            "title": "Beethoven 5",
            "label": "DG",
            "year": 1975,
            "completeness": "complete",
            "tracks": [
                {"deezer_id": "1", "title": "I. Allegro con brio", "duration": 439, "movement_position": 1},
                {"deezer_id": "2", "title": "II. Andante con moto", "duration": 594, "movement_position": 2},
                {"deezer_id": "3", "title": "III. Scherzo", "duration": 308, "movement_position": 3},
                {"deezer_id": "4", "title": "IV. Allegro", "duration": 660, "movement_position": 4},
            ],
        },
        "releases": [],
        "audio_status": {"status": "unknown"},
    }
    cat.set_cached_interpretations(b5["id"], {"work_id": b5["id"], "queries": ["Beethoven Op. 67"], "recordings": [rec], "total_albums_examined": 1})
    cat.upsert_performer({"id": "perf:kleiber", "name": "Carlos Kleiber", "role": "conductor"})

    monkeypatch.setattr("shared.classic.resolver.search_ytmusic_albums", lambda *a, **kw: [])
    create_user("owner", password="secret123", role=ROLE_ADMIN)
    api_mod.app.config["TESTING"] = True
    with api_mod.app.test_client() as client:
        assert client.post("/api/auth/login", json={"username": "owner", "password": "secret123"}).status_code == 200
        assert client.get("/api/classic/composers").status_code == 200
        assert client.get("/api/classic/composers/composer:beethoven").status_code == 200
        assert client.get("/api/classic/works/work:beethoven-symphony-5/interpretations").status_code == 200
        assert client.get("/api/classic/recordings/rec:test-b5").status_code == 200
        assert client.get("/api/classic/performers/perf:kleiber").status_code == 200

        res = client.post("/api/classic/recordings/rec:test-b5/resolve", json={"work_id": b5["id"]}).get_json()
        assert res["status"] == "unresolved"
        assert len(res["choices"]) == 6

        unavail = client.post(
            "/api/classic/recordings/rec:test-b5/resolve-choice",
            json={"choice": "unavailable", "work_id": b5["id"]},
        ).get_json()
        assert unavail["status"] == "unavailable"

        # Preferences, playlists, history, import preview, traces, radio
        assert client.put("/api/classic/preferences", json={"title_language_mode": "original", "developer_traces": True}).status_code == 200
        pl = client.post("/api/classic/library/playlists", json={"name": "Vienna"}).get_json()
        assert client.post(f"/api/classic/library/playlists/{pl['id']}/items", json={"work_id": b5["id"]}).status_code == 201
        assert client.post("/api/classic/library/history", json={"work_id": b5["id"], "title": "Symphony No. 5"}).status_code == 200
        assert client.post("/api/classic/library/history", json={"work_id": b5["id"], "title": "Symphony No. 5"}).status_code == 200
        recent = client.get("/api/classic/home").get_json()["recent_history"]
        assert [entry["work_id"] for entry in recent].count(b5["id"]) == 1
        page = client.get("/api/classic/composers/composer:bach/works?genre=Keyboard&limit=10&offset=10").get_json()
        assert page["offset"] == 10 and len(page["works"]) == 10 and page["total"] > 20
        assert client.get("/api/classic/import/soundsible").status_code == 200
        assert client.post("/api/classic/import/soundsible", json={}).status_code == 200
        assert client.get("/api/classic/traces?work_id=work:beethoven-symphony-5").status_code == 200
        radio = client.get("/api/classic/radio?epoch=Romantic").get_json()
        assert len(radio["works"]) >= 1

    catalogue.close_catalogue_store()
    library.close_classic_library_stores()


def test_c0_fixture_evaluation_passes(tmp_path: Path):
    summary = run_fixture_eval()
    assert summary["corpus_count"] == 50
    assert summary["all_eight_genres_present"] is True
    assert summary["track_assignment"]["precision"] == 1.0
    assert summary["track_assignment"]["recall"] == 1.0
    assert summary["album_matching"]["accuracy"] == 1.0

    md_path = tmp_path / "C0_BASELINE.md"
    assert eval_main(["--mode", "fixture", "--markdown", str(md_path)]) == 0
    assert md_path.is_file()
