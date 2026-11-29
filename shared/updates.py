"""Tell the owner about a newer release, and install it where that is safe.

The running engine asks GitHub for the newest release in the background when
it starts and then at most once every 12 hours (`status`). Every installation
shows that notice. Only one kind of installation installs the release itself:
a git checkout without local changes, started by `run.py --daemon` on Linux or
macOS. That covers a terminal, tmux, the menu and the systemd unit, because the
engine restarts by replacing its own process image (`os.execv`): the process ID
stays the same, so whatever supervises it sees no exit. A container, the
desktop app, Windows and a modified checkout cannot, and get the notice with
the documented manual steps instead.

Installing happens in two halves so that the running engine never changes the
code it is running:

1. `request_update` (in the engine) checks that the checkout can move to the
   release, fetches the release tag, writes the target into the update journal
   and asks the server to stop. `restart_if_requested` then re-executes
   `run.py` with the same arguments.
2. `apply_pending` (at the top of the new `run.py`, before the virtualenv
   bootstrap) moves the checkout to the release, runs `npm ci` when the web
   player's lockfile changed, and starts `run.py` once more, so that nothing
   imported from the old commit stays loaded. The bootstrap then installs the
   Python requirements the release declares, as after any manual `git pull`.

The journal lives in the git directory, so it never shows up as a change in
the checkout. It stays in the "starting" state until the new engine is ready
to serve (`confirm_started`). An engine that fails before that point is rolled
back to the previous commit: at once when the failure raises in this process
(`recover_failed_start`), or on the next start when the process died.

Only the standard library is used: `run.py` imports this before the virtualenv
exists.
"""

from __future__ import annotations

import json
import logging
import os
import re
import shutil
import subprocess
import sys
import threading
import time
import traceback
from pathlib import Path
from urllib.request import Request, urlopen

from shared.version import resolve_version

logger = logging.getLogger(__name__)

ROOT = Path(__file__).resolve().parent.parent
RELEASES_URL = "https://api.github.com/repos/Arzuparreta/soundsible/releases/latest"
CHECK_INTERVAL_SEC = 12 * 3600
#: After a failed check, try again sooner than the full interval.
RETRY_INTERVAL_SEC = 3600
JOURNAL_NAME = "soundsible-update.json"
GIT_TIMEOUT_SEC = 120
NPM_TIMEOUT_SEC = 900

_SEMVER = re.compile(r"v?(\d+)\.(\d+)\.(\d+)")

_latest: dict | None = None
_next_check = 0.0
_checking = False
_restart_supported = False
_restart_requested = False
_update_lock = threading.Lock()


class UpdateRefused(Exception):
    """The update cannot start. `code` says why, for the client."""

    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code = code


def parse_version(value: object) -> tuple[int, int, int] | None:
    """A release version as numbers, or ``None`` for anything else.

    A prerelease (`0.44.0-rc.1`) and a build from `main` (`edge`) are not
    releases, so neither is offered an update nor offered as one.
    """
    match = _SEMVER.fullmatch(str(value or "").strip())
    return tuple(int(part) for part in match.groups()) if match else None


def check_enabled() -> bool:
    value = os.environ.get("SOUNDSIBLE_UPDATE_CHECK", "").strip().lower()
    return value not in {"0", "false", "off", "no"}


# ── The newest release ──────────────────────────────────────────────────


def _fetch_latest() -> dict | None:
    request = Request(RELEASES_URL, headers={
        "Accept": "application/vnd.github+json",
        "User-Agent": "Soundsible",
    })
    with urlopen(request, timeout=10) as response:
        data = json.load(response)
    tag = data.get("tag_name")
    if data.get("draft") or data.get("prerelease") or not parse_version(tag):
        return None
    return {"tag": tag, "version": tag.lstrip("v"), "url": data.get("html_url")}


def _refresh() -> None:
    global _latest, _next_check, _checking
    try:
        _latest = _fetch_latest()
        _next_check = time.time() + CHECK_INTERVAL_SEC
    except Exception as error:
        logger.info("Update check failed: %s", error)
        _next_check = time.time() + RETRY_INTERVAL_SEC
    finally:
        _checking = False


def check_in_background() -> None:
    """Start a check when one is due. Never blocks the caller."""
    global _checking
    if not check_enabled() or _checking or time.time() < _next_check:
        return
    _checking = True
    threading.Thread(target=_refresh, name="update-check", daemon=True).start()


# ── The checkout ────────────────────────────────────────────────────────


def _git(*args: str, timeout: float = GIT_TIMEOUT_SEC) -> subprocess.CompletedProcess:
    return subprocess.run(["git", "-C", str(ROOT), *args], capture_output=True, text=True, timeout=timeout)


def _git_dir() -> Path | None:
    """The checkout's git directory; a worktree's `.git` is a file naming it."""
    dot = ROOT / ".git"
    if dot.is_dir():
        return dot
    try:
        text = dot.read_text(encoding="utf-8").strip()
    except OSError:
        return None
    if not text.startswith("gitdir:"):
        return None
    path = Path(text[len("gitdir:"):].strip())
    return path if path.is_absolute() else (ROOT / path).resolve()


def _blocker() -> str | None:
    """Why this installation cannot install a release itself, or ``None``."""
    if not _restart_supported or os.name != "posix" or _git_dir() is None:
        return "unsupported"
    if not os.access(ROOT, os.W_OK) or not shutil.which("git") or not shutil.which("npm"):
        return "unsupported"
    try:
        changes = _git("status", "--porcelain", "--untracked-files=no", timeout=30)
    except (OSError, subprocess.TimeoutExpired):
        return "unsupported"
    if changes.returncode != 0:
        return "unsupported"
    return "modified" if changes.stdout.strip() else None


# ── The journal ─────────────────────────────────────────────────────────


def _journal_path() -> Path | None:
    git_dir = _git_dir()
    return git_dir / JOURNAL_NAME if git_dir else None


def _read_journal() -> dict | None:
    path = _journal_path()
    if path is None:
        return None
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    return data if isinstance(data, dict) else None


def _write_journal(data: dict) -> None:
    path = _journal_path()
    if path is None:
        raise UpdateRefused("unsupported", "This installation has no git directory.")
    temporary = path.with_name(path.name + ".tmp")
    temporary.write_text(json.dumps(data), encoding="utf-8")
    os.replace(temporary, path)


def _clear_journal() -> None:
    path = _journal_path()
    if path is not None:
        path.unlink(missing_ok=True)


# ── What the engine reports ─────────────────────────────────────────────


def status() -> dict:
    """The newest release, and whether this installation can install it."""
    check_in_background()
    current = resolve_version()
    latest = _latest
    mine, theirs = parse_version(current), parse_version(latest and latest["version"])
    available = bool(mine and theirs and theirs > mine)
    reason = _blocker() if available else None
    journal = _read_journal() or {}
    error = None
    if journal.get("state") == "failed":
        error = {"version": str(journal.get("target", "")).lstrip("v"), "message": journal.get("message", "")}
    return {
        "current": current,
        "latest": latest["version"] if latest else None,
        "notes_url": latest["url"] if latest else None,
        "available": available,
        "can_apply": available and reason is None,
        "reason": reason,
        "error": error,
    }


def enable_restart() -> None:
    """Called by `run.py --daemon`: this process can re-execute itself."""
    global _restart_supported
    _restart_supported = True


def request_update() -> str:
    """Prepare the newest release and ask for a restart. Returns its version."""
    global _restart_requested
    if not _update_lock.acquire(blocking=False):
        raise UpdateRefused("busy", "An update is already starting.")
    try:
        current = status()
        if not current["can_apply"]:
            raise UpdateRefused(current["reason"] or "unavailable", "No update can be installed here.")
        tag = _latest["tag"]
        fetched = _git("fetch", "--quiet", "--no-tags", "origin", f"refs/tags/{tag}:refs/tags/{tag}")
        if fetched.returncode != 0:
            raise UpdateRefused("fetch", f"Could not fetch {tag}: {fetched.stderr.strip()[-400:]}")
        previous = _git("rev-parse", "HEAD").stdout.strip()
        if _git("merge-base", "--is-ancestor", "HEAD", tag).returncode != 0:
            raise UpdateRefused("diverged", f"This checkout has commits that {tag} does not contain.")
        if _requirements_change(tag) and not _environment_is_exclusive():
            raise UpdateRefused("shared_environment", f"{tag} changes the Python requirements, and another "
                                "Soundsible process uses this virtualenv. Quit the menu, or stop the other "
                                "engine, and start this one with run.py --daemon.")
        _write_journal({"state": "pending", "target": tag, "previous": previous})
        _restart_requested = True
        logger.info("Update to %s requested; restarting.", tag)
        return tag.lstrip("v")
    finally:
        _update_lock.release()


def _requirements_change(tag: str) -> bool:
    return _git("diff", "--quiet", "HEAD", tag, "--", "requirements.txt").returncode != 0


def _environment_is_exclusive() -> bool:
    from shared.runtime_updates import environment_is_exclusive

    return environment_is_exclusive()


def _reexec() -> None:
    """Replace this process with a fresh `run.py`, keeping its ID and arguments."""
    sys.stdout.flush()
    sys.stderr.flush()
    os.execv(sys.executable, [sys.executable, str(ROOT / "run.py"), *sys.argv[1:]])


def restart_if_requested() -> None:
    """Start the requested release once the server has stopped."""
    if _restart_requested:
        _reexec()


def confirm_started() -> None:
    """The new version is ready to serve: the update is complete."""
    journal = _read_journal()
    if journal and journal.get("state") == "starting" and journal.get("pid") == os.getpid():
        _clear_journal()
        logger.info("Update to %s complete.", journal.get("target"))


# ── What `run.py` does before the bootstrap ─────────────────────────────


def _commit(ref: str) -> str:
    return _git("rev-parse", "--verify", "--quiet", f"{ref}^{{commit}}").stdout.strip()


def _move(source: str, target: str) -> None:
    """Point the checkout at `target`, and match `ui_web/node_modules` to it."""
    moved = _git("reset", "--quiet", "--keep", target)
    if moved.returncode != 0:
        raise RuntimeError(f"git reset --keep {target} failed: {moved.stderr.strip()[-400:]}")
    lockfile_changed = _git("diff", "--quiet", source, target, "--", "ui_web/package-lock.json").returncode != 0
    if lockfile_changed:
        _install_web_dependencies()


def _install_web_dependencies() -> None:
    installed = subprocess.run(["npm", "ci"], cwd=ROOT / "ui_web", timeout=NPM_TIMEOUT_SEC)
    if installed.returncode != 0:
        raise RuntimeError(f"npm ci failed with status {installed.returncode}")


def _roll_back(journal: dict, message: str) -> None:
    target, previous = journal.get("target", ""), journal.get("previous", "")
    print(f"Update to {target} failed: {message}", flush=True)
    print(f"Going back to {previous[:12]}...", flush=True)
    try:
        _move(target, previous)
    except (OSError, RuntimeError, subprocess.TimeoutExpired) as error:
        print(f"Rollback incomplete: {error}", flush=True)
    _write_journal({"state": "failed", "target": target, "previous": previous, "message": message})


def apply_pending() -> None:
    """Install a requested release, or undo one whose engine never started.

    Whenever this changes the checkout it starts `run.py` again: this process
    has already imported modules (this one among them) from the code it moved
    away from.
    """
    journal = _read_journal()
    if not journal:
        return
    state = journal.get("state")
    if state == "starting" and journal.get("pid") != os.getpid():
        # Somebody moved the checkout by hand since: their choice stands.
        if _commit("HEAD") != _commit(journal.get("target", "")):
            _clear_journal()
            return
        _roll_back(journal, "The new version stopped before it was ready.")
        _reexec()
        return
    if state != "pending":
        return
    target, previous = journal.get("target", ""), journal.get("previous", "")
    print(f"Updating Soundsible to {target}...", flush=True)
    try:
        if _git("merge-base", "--is-ancestor", "HEAD", target).returncode != 0:
            raise RuntimeError(f"HEAD is no longer an ancestor of {target}")
        _move(previous, target)
    except (OSError, RuntimeError, subprocess.TimeoutExpired) as error:
        _roll_back(journal, str(error))
    else:
        _write_journal({**journal, "state": "starting", "pid": os.getpid()})
    _reexec()


def recover_failed_start() -> None:
    """The new version failed to start in this process: roll back and restart."""
    journal = _read_journal()
    if not journal or journal.get("state") != "starting" or journal.get("pid") != os.getpid():
        return
    # The process is replaced next, so the traceback is written now or never.
    traceback.print_exc()
    _roll_back(journal, "The new version failed to start; see the engine log.")
    _reexec()
