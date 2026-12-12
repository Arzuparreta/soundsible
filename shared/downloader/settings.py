"""The downloader's admin settings: one dotenv file in the config directory.

Settings → Downloads writes it: output folder, quality, cloud bucket
credentials, cookie sources and the yt-dlp / curl-cffi auto-updates.

It used to be `odst_tool/.env` inside the checkout, which a Docker container
lost on every recreate and a desktop bundle could not keep. The first read
adopts that file when the new one does not exist yet; the old file is left
where it was.
"""

from __future__ import annotations

import logging
import os
import shutil
import tempfile
import threading
from pathlib import Path
from typing import Dict, Mapping, Optional

from shared.runtime import get_config_dir

logger = logging.getLogger(__name__)

FILE_NAME = "downloader.env"
_LEGACY_PATH = Path(__file__).resolve().parents[2] / "odst_tool" / ".env"

PREFERENCE_KEYS = {
    "quality": "DEFAULT_QUALITY",
    "auto_update_ytdlp": "YTDLP_AUTO_UPDATE",
    "auto_update_curl_cffi": "CURL_CFFI_AUTO_UPDATE",
}

_lock = threading.RLock()
_cache: Dict[Path, Dict[str, str]] = {}


def settings_path() -> Path:
    return get_config_dir() / FILE_NAME


def _adopt_legacy(path: Path) -> None:
    if path.exists() or not _LEGACY_PATH.is_file():
        return
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(_LEGACY_PATH, path)
        logger.info("Downloader settings moved from %s to %s", _LEGACY_PATH, path)
    except OSError as exc:
        logger.warning("Could not adopt %s: %s", _LEGACY_PATH, exc)


def read_settings() -> Dict[str, str]:
    """The settings file as a dict, read from disk once per path."""
    path = settings_path()
    with _lock:
        cached = _cache.get(path)
        if cached is None:
            from dotenv import dotenv_values

            _adopt_legacy(path)
            cached = {k: v for k, v in dotenv_values(path).items() if v is not None} if path.exists() else {}
            _cache[path] = cached
        return dict(cached)


def setting(key: str, default: Optional[str] = None) -> Optional[str]:
    return read_settings().get(key, default)


def write_settings(values: Mapping[str, str]) -> None:
    """Write `values` into the settings file, keeping every other line."""
    from dotenv import set_key

    path = settings_path()
    with _lock:
        _adopt_legacy(path)
        path.parent.mkdir(parents=True, exist_ok=True)
        # Stage a complete update. dotenv replaces the file for each key,
        # so a failure halfway through must leave the live configuration intact.
        with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as file:
            staged = Path(file.name)
        try:
            if path.exists():
                shutil.copy2(path, staged)
            for key, value in values.items():
                set_key(str(staged), key, str(value))
            staged.replace(path)
        finally:
            staged.unlink(missing_ok=True)
        _cache.pop(path, None)


def export_to_environ() -> None:
    """Expose the settings as environment variables that are not already set.

    Code that reads `os.environ` (an output folder override, cloud
    credentials) sees the saved settings this way, as it did when the old
    file was loaded with `load_dotenv`.
    """
    for key, value in read_settings().items():
        os.environ.setdefault(key, value)



def downloader_preferences(values: Mapping[str, str]) -> dict[str, str | bool]:
    from shared.downloader.config import DOWNLOAD_QUALITIES
    from shared.runtime_updates import enabled_runtime_packages

    quality = values.get("DEFAULT_QUALITY", "high")
    if quality == "standard":
        quality = "low"
    _, updates = enabled_runtime_packages(values)
    return {
        "quality": quality if quality in DOWNLOAD_QUALITIES else "high",
        "auto_update_ytdlp": updates["YTDLP_AUTO_UPDATE"],
        "auto_update_curl_cffi": updates["CURL_CFFI_AUTO_UPDATE"],
    }


def apply_settings(values: Mapping[str, str]) -> dict[str, str | bool]:
    """Persist changes, then refresh the runtime configuration used by new jobs."""
    from shared.acquisition import download_pump

    with _lock:
        write_settings(values)
        os.environ.update(values)
        if "OUTPUT_DIR" in values:
            from shared.app_config import set_output_dir
            from shared.constants import DEFAULT_CONFIG_DIR

            output_dir = values["OUTPUT_DIR"]
            set_output_dir(output_dir)
            # The desktop player reads this path independently of its cwd.
            try:
                cfg = Path(DEFAULT_CONFIG_DIR).expanduser()
                cfg.mkdir(parents=True, exist_ok=True)
                (cfg / "output_dir").write_text(output_dir.strip())
            except OSError:
                logger.warning("Could not save the desktop downloader output directory", exc_info=True)
        download_pump.downloader_service = None
        return downloader_preferences(read_settings())
