"""Keep ``ui_web/dist`` in sync with the SolidJS source tree.

The Station engine serves the Vite production bundle, not TypeScript source.
Call :func:`ensure_ui_dist` on API boot and before serving ``/player`` so a
stale or missing ``dist/`` is rebuilt automatically when Node is available.
"""

from __future__ import annotations

import logging
from hashlib import sha256
import json
import os
import shutil
import stat
import subprocess
import threading
from pathlib import Path
from typing import Optional

logger = logging.getLogger(__name__)

_REPO_ROOT = Path(__file__).resolve().parent.parent
_DEFAULT_UI_WEB = _REPO_ROOT / "ui_web"
_INPUT_FILES = (
    "index.html",
    "tv.html",
    "classic.html",
    "package.json",
    "package-lock.json",
    "vite.config.js",
    "tsconfig.json",
    "vitest.config.ts",
)
_LOCK = threading.Lock()
_INPUT_MANIFEST = '.soundsible-inputs.json'


def _truthy_env(name: str) -> bool:
    return os.environ.get(name, "").strip().lower() in ("1", "true", "yes", "on")


def _input_signature(root: Path):
    """One stat per input; directory entries avoid rglob's repeated probes."""
    digest = sha256()
    newest = 0

    def record(relative, info):
        nonlocal newest
        newest = max(newest, info.st_mtime_ns)
        digest.update(os.fsencode(relative) + b'\0'
                      + f'{info.st_mtime_ns}:{info.st_size}\0'.encode('ascii'))

    for name in _INPUT_FILES:
        path = root / name
        try:
            info = path.stat()
        except FileNotFoundError:
            continue
        if stat.S_ISREG(info.st_mode):
            record(name, info)
    pending = [(root / 'src', 'src'), (root / 'public', 'public')]
    while pending:
        directory, relative = pending.pop()
        try:
            with os.scandir(directory) as entries:
                for entry in sorted(entries, key=lambda item: item.name):
                    if entry.is_dir(follow_symlinks=False):
                        pending.append((entry.path, relative + '/' + entry.name))
                    elif entry.is_file():
                        record(relative + '/' + entry.name, entry.stat())
        except FileNotFoundError:
            continue
    for name in ('logo-app-rounded.svg', 'logo-mark.svg'):
        logo = root.parent / 'branding' / name
        try:
            info = logo.stat()
            if stat.S_ISREG(info.st_mode):
                record(f'../branding/{name}', info)
        except FileNotFoundError:
            pass
    return digest.hexdigest(), newest


def _required_outputs(root: Path) -> tuple[str, ...]:
    """Require secondary HTML entries in dist whenever the source tree declares them."""
    outputs = ["index.html"]
    for name in ("tv.html", "classic.html"):
        if (root / name).is_file():
            outputs.append(name)
    return tuple(outputs)


def _bundle_signature(output_stats: list[os.stat_result]) -> list:
    if len(output_stats) == 1:
        return [output_stats[0].st_mtime_ns, output_stats[0].st_size]
    return [[st.st_mtime_ns, st.st_size] for st in output_stats]


def ui_dist_is_stale(ui_web: Path | None = None) -> bool:
    """True when ``dist/`` outputs are missing or older than UI sources."""
    root = ui_web or _DEFAULT_UI_WEB
    outputs = [root / "dist" / name for name in _required_outputs(root)]
    if not all(path.is_file() for path in outputs):
        return True
    try:
        output_stats = [path.stat() for path in outputs]
        signature, newest = _input_signature(root)
    except OSError:
        return True
    try:
        recorded = json.loads((root / 'dist' / _INPUT_MANIFEST).read_text())
    except (OSError, ValueError):
        # Bundles built before input manifests retain the mtime contract.
        return newest > min(st.st_mtime_ns for st in output_stats)
    return recorded != {'inputs': signature, 'bundle': _bundle_signature(output_stats)}


def ensure_ui_dist(
    *,
    ui_web: Path | None = None,
    external_dist: Path | None = None,
    skip_external_dist: bool = True,
    force: bool = False,
) -> bool:
    """Rebuild ``ui_web/dist`` when missing/stale.

    Returns True when a usable ``dist/index.html`` exists afterwards.
    Never raises — build failures are logged so the engine can still start
    with an older bundle (or fall back to the Vite source shell).
    """
    if _truthy_env("SOUNDSIBLE_SKIP_UI_BUILD"):
        root = ui_web or _DEFAULT_UI_WEB
        return all((root / "dist" / name).is_file() for name in _required_outputs(root))

    if skip_external_dist:
        external = external_dist
        if external is None:
            env_dist = os.environ.get("SOUNDSIBLE_UI_DIST", "").strip()
            external = Path(env_dist) if env_dist else None
        if external is not None:
            # Desktop/sidecar serves a bundled tree; do not rebuild repo sources.
            return True

    root = (ui_web or _DEFAULT_UI_WEB).resolve()
    required = _required_outputs(root)
    dist_index = root / "dist" / "index.html"

    with _LOCK:
        if not force and not ui_dist_is_stale(root):
            return True

        npm = shutil.which("npm")
        if not npm:
            if dist_index.is_file():
                logger.warning(
                    "ui_web/dist is stale (or missing inputs changed) but npm was not found; serving existing bundle"
                )
                return True
            logger.error("ui_web/dist is missing and npm was not found; cannot build the web player")
            return False

        if not (root / "node_modules").is_dir():
            if dist_index.is_file():
                logger.warning(
                    "ui_web/node_modules missing; cannot rebuild. Serving existing ui_web/dist"
                )
                return True
            logger.error(
                "ui_web/dist and node_modules are missing. Run: cd ui_web && npm ci && npm run build"
            )
            return False

        logger.info("Rebuilding ui_web/dist (source newer than bundle)…")
        try:
            signature, _ = _input_signature(root)
            # Vite only — typecheck stays in ``npm test`` / ``npm run build``.
            result = subprocess.run(
                [npm, "exec", "--", "vite", "build"],
                cwd=str(root),
                capture_output=True,
                text=True,
                check=False,
            )
        except OSError as exc:
            logger.error("Failed to run vite build: %s", exc)
            return dist_index.is_file()

        if result.returncode != 0:
            tail = (result.stderr or result.stdout or "").strip()
            if len(tail) > 2000:
                tail = tail[-2000:]
            logger.error("ui_web vite build failed (exit %s):\n%s", result.returncode, tail)
            return dist_index.is_file()

        outputs = [root / "dist" / name for name in required]
        missing = [path.name for path in outputs if not path.is_file()]
        if missing:
            logger.error("ui_web vite build finished but dist outputs are still missing: %s", ", ".join(missing))
            return False

        try:
            # Record the inputs seen BEFORE building. An edit during the build
            # therefore stays stale on the next render instead of being hidden.
            from shared.atomic_file import publish, text_pieces
            output_stats = [path.stat() for path in outputs]
            publish(root / 'dist' / _INPUT_MANIFEST, text_pieces([json.dumps({
                'inputs': signature, 'bundle': _bundle_signature(output_stats)})]))
        except OSError:
            logger.warning('Could not record UI build inputs', exc_info=True)

        logger.info("ui_web/dist rebuilt successfully")
        return True


def ensure_ui_dist_cli(argv: Optional[list[str]] = None) -> int:
    import argparse

    parser = argparse.ArgumentParser(description="Rebuild ui_web/dist when source is newer.")
    parser.add_argument("--force", action="store_true", help="Rebuild even if dist looks current.")
    parser.add_argument(
        "--ui-web",
        type=Path,
        default=None,
        help="Path to the ui_web directory (default: repo ui_web/).",
    )
    args = parser.parse_args(argv)
    ok = ensure_ui_dist(ui_web=args.ui_web, skip_external_dist=False, force=args.force)
    return 0 if ok else 1
