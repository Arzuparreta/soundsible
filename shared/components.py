"""First-party component registry, installation state, and release verification.

Soundsible runs as one base engine (`soundsible-base`) plus optional first-party
product components (`soundsible-main` and `soundsible-classic`). Components share
accounts, devices, and the content-addressed audio pool while keeping product
stores, routes, and web shells isolated.
"""

from __future__ import annotations

import hashlib
import hmac
import importlib
import json
import logging
import os
import re
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Callable, Mapping, Optional, Sequence

from shared.atomic_file import publish, text_pieces
from shared.runtime import get_config_dir, get_data_dir, get_log_dir
from shared.identity.user_context import current_user_id, user_config_dir, users_config_root
from shared.version import resolve_version

logger = logging.getLogger(__name__)

BASE_COMPONENT = "soundsible-base"
MAIN_COMPONENT = "soundsible-main"
CLASSIC_COMPONENT = "soundsible-classic"

FIRST_PARTY_COMPONENTS = (BASE_COMPONENT, MAIN_COMPONENT, CLASSIC_COMPONENT)
_COMPONENT_ALIASES = {
    "base": BASE_COMPONENT,
    BASE_COMPONENT: BASE_COMPONENT,
    "main": MAIN_COMPONENT,
    "soundsible": MAIN_COMPONENT,
    MAIN_COMPONENT: MAIN_COMPONENT,
    "classic": CLASSIC_COMPONENT,
    CLASSIC_COMPONENT: CLASSIC_COMPONENT,
}
#: Where each product lives. The base imports a product only by this name, and
#: only when it is present: a station without Classic still starts.
PRODUCT_MODULES = {
    MAIN_COMPONENT: "shared.main",
    CLASSIC_COMPONENT: "shared.classic",
}
_SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
_COMPONENTS_FILENAME = "components.json"


@dataclass
class ComponentSpec:
    """Registration descriptor for a first-party Soundsible product component."""

    id: str
    name: str
    description: str
    required: bool = False
    web_path: Optional[str] = None
    api_prefix: Optional[str] = None
    #: The Flask blueprints the product serves, mounted by `mount_registered_blueprints`.
    blueprints: Optional[Callable[[], Sequence[Any]]] = None
    data_paths_fn: Optional[Callable[[], list[Path]]] = None
    close_stores_fn: Optional[Callable[[], None]] = None
    on_start: Optional[Callable[[], None]] = None
    on_stop: Optional[Callable[[], None]] = None
    #: The features this component offers when enabled, from the vocabulary in
    #: `shared/contracts/api/session.schema.json` (see `shared/capabilities.py`).
    capabilities: tuple[str, ...] = ()


_COMPONENTS: dict[str, ComponentSpec] = {}


def _ensure_builtin_specs() -> None:
    if BASE_COMPONENT not in _COMPONENTS:
        _COMPONENTS[BASE_COMPONENT] = ComponentSpec(
            id=BASE_COMPONENT,
            name="Soundsible Base",
            description="Accounts, sessions, devices, remote control, playback state, downloads, loudness, and scrobbling.",
            required=True,
            # Controlling other devices, acquiring audio, keeping it on a device.
            capabilities=(
                "remote", "downloads", "offline", "download_queue", "downloader_preferences",
                "paired_device_management", "scrobbling", "account_admin",
            ),
        )
    if MAIN_COMPONENT not in _COMPONENTS:
        _COMPONENTS[MAIN_COMPONENT] = ComponentSpec(
            id=MAIN_COMPONENT,
            name="Soundsible",
            description="Song, album, and artist library, Discover, Auto DJ, podcasts, Live, OpenSubsonic, and the /player/ web app.",
            required=False,
            web_path="/player/",
            api_prefix="/api",
        )


def register_component(spec: ComponentSpec) -> ComponentSpec:
    """Register a first-party component spec in the base registry."""
    _ensure_builtin_specs()
    if spec.id not in FIRST_PARTY_COMPONENTS:
        raise ValueError(f"Unsupported third-party or unknown component: {spec.id!r}")
    _COMPONENTS[spec.id] = spec
    return spec


def get_component(component_id: str) -> Optional[ComponentSpec]:
    _ensure_builtin_specs()
    return _COMPONENTS.get(component_id)


def list_registered_components() -> list[ComponentSpec]:
    _ensure_builtin_specs()
    return [_COMPONENTS[cid] for cid in FIRST_PARTY_COMPONENTS if cid in _COMPONENTS]


def enabled_specs() -> list[ComponentSpec]:
    """The registered components that are enabled, the base first."""
    return [spec for spec in list_registered_components() if is_component_enabled(spec.id)]


def components_state_path(config_dir: Optional[Path] = None) -> Path:
    root = config_dir.expanduser().resolve() if config_dir is not None else get_config_dir()
    return root / _COMPONENTS_FILENAME


def _parse_components_env(raw: Optional[str]) -> set[str]:
    enabled = {BASE_COMPONENT}
    if raw is None or not raw.strip():
        # Default source-checkout / standard Docker posture enables both products
        # so both /player/ and /classic/ are testable on first launch.
        enabled.update({MAIN_COMPONENT, CLASSIC_COMPONENT})
        return enabled
    for token in raw.split(","):
        key = token.strip().lower()
        if not key:
            continue
        mapped = _COMPONENT_ALIASES.get(key)
        if mapped:
            enabled.add(mapped)
        else:
            logger.warning("Ignoring unknown component token in SOUNDSIBLE_COMPONENTS: %r", token)
    return enabled


def _default_state_payload(environment: Optional[Mapping[str, str]] = None) -> dict[str, Any]:
    env = environment if environment is not None else os.environ
    enabled = _parse_components_env(env.get("SOUNDSIBLE_COMPONENTS"))
    version = resolve_version()
    return {
        "schema": 1,
        "base_version": version,
        "components": {
            cid: {
                "installed": cid in enabled,
                "enabled": cid in enabled,
                "version": version if cid in enabled else None,
            }
            for cid in FIRST_PARTY_COMPONENTS
        },
    }


def bootstrap_components_from_env(
    config_dir: Path,
    environment: Optional[Mapping[str, str]] = None,
) -> bool:
    """Create ``components.json`` once from ``SOUNDSIBLE_COMPONENTS`` if absent."""
    path = components_state_path(config_dir)
    if path.exists():
        return False
    payload = _default_state_payload(environment)
    publish(path, text_pieces([json.dumps(payload, indent=2) + "\n"]))
    return True


def _load_state() -> dict[str, Any]:
    path = components_state_path()
    if path.is_file():
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
            if isinstance(data, dict) and isinstance(data.get("components"), dict):
                base_default = _default_state_payload()
                merged = dict(base_default["components"])
                for cid, entry in data["components"].items():
                    if cid in FIRST_PARTY_COMPONENTS and isinstance(entry, dict):
                        merged[cid] = {
                            "installed": bool(entry.get("installed", cid == BASE_COMPONENT)),
                            "enabled": bool(entry.get("enabled", cid == BASE_COMPONENT)),
                            "version": entry.get("version"),
                        }
                merged[BASE_COMPONENT] = {
                    "installed": True,
                    "enabled": True,
                    "version": resolve_version(),
                }
                return {
                    "schema": 1,
                    "base_version": resolve_version(),
                    "components": merged,
                }
        except (OSError, ValueError, json.JSONDecodeError) as exc:
            logger.warning("Could not read components state %s: %s", path, exc)
    return _default_state_payload()


def _save_state(state: dict[str, Any]) -> None:
    path = components_state_path()
    publish(path, text_pieces([json.dumps(state, indent=2) + "\n"]))


def is_component_enabled(component_id: str) -> bool:
    if component_id == BASE_COMPONENT:
        return True
    if component_id not in FIRST_PARTY_COMPONENTS:
        return False
    state = _load_state()
    entry = state["components"].get(component_id, {})
    return bool(entry.get("installed") and entry.get("enabled"))


def account_uses_classic(user_id: Optional[str] = None) -> bool:
    """True only when this account already owns Classic listener data."""
    uid = user_id or current_user_id()
    if not uid:
        return False
    try:
        db_path = user_config_dir(uid, create=False) / "classic_library.db"
    except Exception:
        return False
    return db_path.is_file()


def _classic_data_paths(spec: Optional[ComponentSpec]) -> list[Path]:
    paths: list[Path] = []
    if spec and spec.data_paths_fn:
        paths.extend(spec.data_paths_fn())
    else:
        paths.append(get_data_dir() / "classic_catalogue.db")
        paths.append(get_log_dir() / "classic-resolution.jsonl")
    users_root = users_config_root()
    if users_root.is_dir():
        for user_dir in users_root.iterdir():
            if user_dir.is_dir():
                for suffix in ("", "-wal", "-shm"):
                    candidate = user_dir / f"classic_library.db{suffix}"
                    if candidate.exists():
                        paths.append(candidate)
    # Include SQLite WAL/SHM companions for instance files too.
    expanded: list[Path] = []
    seen: set[Path] = set()
    for p in paths:
        for suffix in ("", "-wal", "-shm"):
            cand = Path(f"{p}{suffix}") if suffix else p
            if cand not in seen:
                seen.add(cand)
                expanded.append(cand)
    return expanded


def _main_data_paths(spec: Optional[ComponentSpec]) -> list[Path]:
    paths: list[Path] = []
    if spec and spec.data_paths_fn:
        paths.extend(spec.data_paths_fn())
    users_root = users_config_root()
    if users_root.is_dir():
        for user_dir in users_root.iterdir():
            if user_dir.is_dir():
                lib = user_dir / "library.db"
                if lib.exists():
                    paths.append(lib)
    return paths


def component_data_paths(component_id: str) -> list[Path]:
    spec = get_component(component_id)
    if component_id == CLASSIC_COMPONENT:
        return _classic_data_paths(spec)
    if component_id == MAIN_COMPONENT:
        return _main_data_paths(spec)
    return []


def component_has_data(component_id: str) -> bool:
    if component_id == BASE_COMPONENT:
        return True
    return any(path.exists() for path in component_data_paths(component_id))


def release_asset_name(component_id: str, version: Optional[str] = None) -> str:
    ver = version or resolve_version()
    return f"{component_id}-{ver}.tar.gz"


def component_status(user_id: Optional[str] = None) -> dict[str, Any]:
    """Current base version, component installation status, and cross-app links."""
    _ensure_builtin_specs()
    state = _load_state()
    version = resolve_version()
    uid = user_id or current_user_id()
    uses_classic = account_uses_classic(uid)

    rows: list[dict[str, Any]] = []
    for cid in FIRST_PARTY_COMPONENTS:
        spec = _COMPONENTS.get(cid)
        entry = state["components"].get(cid, {})
        installed = True if cid == BASE_COMPONENT else bool(entry.get("installed"))
        enabled = True if cid == BASE_COMPONENT else bool(entry.get("enabled") and installed)
        used_by_account = True if cid != CLASSIC_COMPONENT else uses_classic
        rows.append({
            "id": cid,
            "name": spec.name if spec else cid,
            "description": spec.description if spec else "",
            "version": version if installed else None,
            "installed": installed,
            "enabled": enabled,
            "required": spec.required if spec else (cid == BASE_COMPONENT),
            "web_path": spec.web_path if spec else None,
            "api_prefix": spec.api_prefix if spec else None,
            "has_data": component_has_data(cid),
            "used_by_account": used_by_account,
            "can_manage": cid != BASE_COMPONENT,
            "release_asset_name": release_asset_name(cid, version),
        })

    classic_ready = is_component_enabled(CLASSIC_COMPONENT)
    main_ready = is_component_enabled(MAIN_COMPONENT)
    return {
        "version": version,
        "components": rows,
        "links": {
            # C14: shown only to accounts that use both products.
            "classic": "/classic/" if (classic_ready and uses_classic) else None,
            "main": "/player/" if main_ready else None,
        },
        "mobile_apps": {
            "classic_available": classic_ready,
            "main_available": main_ready,
            "releases_url": "https://github.com/Arzuparreta/soundsible/releases",
        },
    }


def install_component(component_id: str) -> dict[str, Any]:
    """Install/enable a first-party component at the base's version."""
    _ensure_builtin_specs()
    if component_id not in FIRST_PARTY_COMPONENTS:
        raise ValueError(f"Unknown component: {component_id}")
    state = _load_state()
    version = resolve_version()
    state["components"][component_id] = {
        "installed": True,
        "enabled": True,
        "version": version,
    }
    _save_state(state)
    spec = get_component(component_id)
    if spec and spec.on_start:
        spec.on_start()
    return {
        "status": "installed",
        "component": component_id,
        "version": version,
        "restart_required": False,
        **component_status(),
    }


def uninstall_component(component_id: str) -> dict[str, Any]:
    """Uninstall/disable a non-required component while preserving its data (Q13)."""
    _ensure_builtin_specs()
    if component_id not in FIRST_PARTY_COMPONENTS:
        raise ValueError(f"Unknown component: {component_id}")
    if component_id == BASE_COMPONENT:
        raise ValueError("soundsible-base cannot be uninstalled")
    spec = get_component(component_id)
    if spec and spec.on_stop:
        spec.on_stop()
    if spec and spec.close_stores_fn:
        spec.close_stores_fn()
    state = _load_state()
    state["components"][component_id] = {
        "installed": False,
        "enabled": False,
        "version": None,
    }
    _save_state(state)
    return {
        "status": "uninstalled",
        "component": component_id,
        "data_preserved": True,
        "restart_required": False,
        **component_status(),
    }


def delete_component_data(component_id: str) -> dict[str, Any]:
    """Explicitly remove a component's stored catalogue, library, and trace files."""
    _ensure_builtin_specs()
    if component_id not in FIRST_PARTY_COMPONENTS:
        raise ValueError(f"Unknown component: {component_id}")
    if component_id == BASE_COMPONENT:
        raise ValueError("soundsible-base data cannot be deleted here")
    spec = get_component(component_id)
    if spec and spec.close_stores_fn:
        spec.close_stores_fn()
    deleted: list[str] = []
    for path in component_data_paths(component_id):
        if path.is_file():
            try:
                path.unlink()
                deleted.append(str(path))
            except OSError as exc:
                logger.warning("Could not delete component data file %s: %s", path, exc)
    return {
        "status": "deleted",
        "component": component_id,
        "deleted_files": deleted,
        **component_status(),
    }


def register_products() -> list[str]:
    """Import every product that is present and let it register its component."""
    registered: list[str] = []
    for component_id, module_name in PRODUCT_MODULES.items():
        try:
            module = importlib.import_module(module_name)
        except ModuleNotFoundError as exc:
            if exc.name != module_name:
                raise
            logger.info("Components: %s is not part of this installation", component_id)
            continue
        module.register()
        registered.append(component_id)
    return registered


def mount_registered_blueprints(app: Any) -> list[str]:
    """Mount blueprints declared by registered first-party components."""
    mounted: list[str] = []
    for spec in list_registered_components():
        if spec.blueprints is None:
            continue
        for bp in spec.blueprints():
            if bp.name not in app.blueprints:
                app.register_blueprint(bp)
                mounted.append(bp.name)
    return mounted


def start_registered_components() -> None:
    """Run each registered component's start hook; one failing does not stop the others."""
    for spec in list_registered_components():
        if spec.on_start is not None:
            try:
                spec.on_start()
            except Exception:
                logger.exception("Components: %s failed to start", spec.id)


def stop_registered_components() -> None:
    for spec in reversed(list_registered_components()):
        if spec.on_stop is not None:
            try:
                spec.on_stop()
            except Exception:
                logger.exception("Components: %s failed to stop", spec.id)


def verify_component_sha256(file_path: Path, expected_hex: str) -> bool:
    """Verify a downloaded component archive against its SHA-256 manifest digest."""
    expected = str(expected_hex or "").strip().lower()
    if not _SHA256_RE.fullmatch(expected) or not file_path.is_file():
        return False
    digest = hashlib.sha256()
    with open(file_path, "rb") as handle:
        while chunk := handle.read(64 * 1024):
            digest.update(chunk)
    return hmac.compare_digest(digest.hexdigest().lower(), expected)


def parse_component_manifest(raw: str | Mapping[str, Any]) -> dict[str, dict[str, str]]:
    """Parse and validate a release component SHA-256 manifest."""
    data = json.loads(raw) if isinstance(raw, str) else raw
    if not isinstance(data, Mapping):
        raise ValueError("Component manifest must be a JSON object")
    raw_components = data.get("components") if isinstance(data.get("components"), Mapping) else data
    if not isinstance(raw_components, Mapping):
        raise ValueError("Component manifest missing components map")
    manifest_version = str(data.get("version") or "").strip()
    out: dict[str, dict[str, str]] = {}
    for cid, row in raw_components.items():
        if cid not in FIRST_PARTY_COMPONENTS:
            continue
        if not isinstance(row, Mapping):
            raise ValueError(f"Invalid manifest entry for {cid}")
        sha = str(row.get("sha256") or "").strip().lower()
        filename = str(row.get("filename") or "").strip()
        version = str(row.get("version") or manifest_version).strip()
        if not _SHA256_RE.fullmatch(sha):
            raise ValueError(f"Invalid SHA-256 digest for {cid}")
        if not filename or "/" in filename or "\\" in filename:
            raise ValueError(f"Invalid filename for {cid}")
        if not version:
            raise ValueError(f"Missing version for {cid}")
        out[cid] = {
            "component": cid,
            "version": version,
            "filename": filename,
            "sha256": sha,
        }
    return out
