"""The web apps one station serves, as ``ui_web/public/web-apps.json`` declares them.

The UI build reads the same file for its HTML inputs and its service workers
(``ui_web/vite.config.js``); the engine reads it to route ``/tv/``,
``/classic/`` and any later app. The build copies it into ``ui_web/dist``,
which is the only copy a packaged engine has.
"""

from __future__ import annotations

import json
from dataclasses import dataclass
from pathlib import Path
from typing import Optional

PLAYER_PATH = "/player/"


@dataclass(frozen=True)
class WebApp:
    id: str
    title: str
    #: Where the station serves it, with a trailing slash.
    path: str
    #: Its HTML entry in the UI build.
    html: str
    #: Its install manifest in the UI build, served at ``<path>manifest.webmanifest``.
    manifest: Optional[str] = None
    #: Its service worker in the UI build, served at ``<path>sw.js``.
    worker: Optional[str] = None
    #: The component that must be enabled for the station to serve it.
    component: Optional[str] = None


def _descriptor_paths(ui_web: Path) -> tuple[Path, ...]:
    return (ui_web / "public" / "web-apps.json", ui_web / "dist" / "web-apps.json")


def load_web_apps(ui_web: Path) -> tuple[WebApp, ...]:
    """Every app the descriptor declares; the source copy wins over the build's."""
    for path in _descriptor_paths(ui_web):
        if path.is_file():
            entries = json.loads(path.read_text(encoding="utf-8"))["apps"]
            return tuple(
                WebApp(
                    id=entry["id"],
                    title=entry["title"],
                    path=entry["path"],
                    html=entry["html"],
                    manifest=entry.get("manifest"),
                    worker=entry.get("worker"),
                    component=entry.get("component"),
                )
                for entry in entries
            )
    raise FileNotFoundError(f"no web-apps.json under {ui_web}")
