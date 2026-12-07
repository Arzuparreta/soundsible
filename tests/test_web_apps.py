"""Every web app ``ui_web/public/web-apps.json`` declares is built and routed the same way."""

from __future__ import annotations

from pathlib import Path

import shared.api as api_mod
from shared.web_apps import PLAYER_PATH, load_web_apps

UI_WEB = Path(__file__).resolve().parent.parent / "ui_web"


def test_every_declared_app_has_its_entry_and_manifest_in_the_source_tree():
    apps = load_web_apps(UI_WEB)
    assert [app.path for app in apps].count(PLAYER_PATH) == 1
    assert len({app.path for app in apps}) == len(apps)
    for app in apps:
        assert app.path.startswith("/") and app.path.endswith("/")
        assert (UI_WEB / app.html).is_file(), app.html
        if app.manifest:
            assert (UI_WEB / "public" / app.manifest).is_file(), app.manifest


def test_every_app_outside_the_player_gets_the_same_routes():
    rules = {rule.rule for rule in api_mod.app.url_map.iter_rules()}
    for app in api_mod.WEB_APPS:
        if app.path == PLAYER_PATH:
            continue
        assert {app.path.rstrip("/"), app.path} <= rules
        assert (f"{app.path}manifest.webmanifest" in rules) == bool(app.manifest)
        assert (f"{app.path}sw.js" in rules) == bool(app.worker)
