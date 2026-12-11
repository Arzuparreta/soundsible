"""Install and update the packaged residential relay on Linux."""

from __future__ import annotations

import argparse
import json
import logging
import os
from pathlib import Path
import re
import socket
import subprocess
import sys
import tempfile
from urllib.request import Request, urlopen
from zipfile import BadZipFile, ZipFile

from shared.main.live.relay_server import is_tailscale_ipv4, serve, wait_for_tailscale_ipv4

REPOSITORY = "Arzuparreta/soundsible"
SIGNER = f"{REPOSITORY}/.github/workflows/release.yml"
ASSET = "soundsible-relay-linux.pyz"
BUNDLE = f"{ASSET}.sigstore.jsonl"
MAX_DOWNLOAD = 1024 * 1024
ROOT = Path("/opt/soundsible-managed-relay")
CONFIG = Path("/etc/soundsible-relay/relay.json")
TRIAL = Path("/run/soundsible-managed-relay.trial")
UNIT_DIR = Path("/etc/systemd/system")
SERVICE = "soundsible-managed-relay.service"
UPDATE = "soundsible-managed-relay-update"
UNITS = (SERVICE, f"{UPDATE}.service", f"{UPDATE}.timer")
PYTHON = "/usr/bin/python3"
LOG = logging.getLogger("soundsible-managed-relay")


def version_parts(tag: str) -> tuple[int, ...]:
    if not re.fullmatch(r"v(?:0|[1-9][0-9]{0,5})(?:\.(?:0|[1-9][0-9]{0,5})){2}", tag):
        raise ValueError(f"Expected a stable version tag, got {tag!r}")
    return tuple(int(part) for part in tag[1:].split("."))


def package_tag(package: Path) -> str:
    with ZipFile(package) as archive, archive.open("relay-version") as version:
        return "v" + version.read(128).decode().strip()


def write_file(path: Path, contents: bytes) -> None:
    """Replace a complete file and sync the directory entry."""
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as staging:
        temporary = Path(staging.name)
        try:
            staging.write(contents)
            os.fchmod(staging.fileno(), 0o644)
            staging.flush()
            os.fsync(staging.fileno())
            temporary.replace(path)
        finally:
            temporary.unlink(missing_ok=True)
    directory = os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY)
    try:
        os.fsync(directory)
    finally:
        os.close(directory)


def systemctl(*args: str) -> None:
    subprocess.run(["systemctl", *args], check=True, timeout=65)


def config() -> dict:
    settings = json.loads(CONFIG.read_text())
    if not isinstance(settings, dict):
        raise ValueError("relay.json must contain a JSON object")
    stations, port = settings.get("stations"), settings.get("port")
    if not isinstance(stations, list) or not stations or not all(
        isinstance(station, str) and is_tailscale_ipv4(station) for station in stations
    ):
        raise ValueError("stations must list allowed Station Tailscale IPv4 addresses")
    if type(port) is not int or not 1024 <= port <= 65535:
        raise ValueError("port must be an integer between 1024 and 65535")
    return settings


def install(package: Path, stations: list[str], port: int) -> None:
    if not all(is_tailscale_ipv4(station) for station in stations) or not 1024 <= port <= 65535:
        raise ValueError("Use Station Tailscale IPv4 addresses and a port between 1024 and 65535")
    tag = package_tag(package)
    version_parts(tag)
    # Refuse to take over an existing relay, user configuration or systemd unit.
    for path in (ROOT, CONFIG, *(UNIT_DIR / unit for unit in UNITS)):
        if path.exists() or path.is_symlink():
            raise ValueError(f"{path} already exists. Use the installed updater for upgrades.")

    relay_ip = wait_for_tailscale_ipv4(10)
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as listener:
        try:
            listener.bind((relay_ip, port))
        except OSError as error:
            raise OSError(f"Cannot bind the relay on {relay_ip}:{port}: {error.strerror}") from error

    ROOT.mkdir(mode=0o755)
    CONFIG.parent.mkdir(mode=0o755, exist_ok=True)
    (ROOT / "releases").mkdir(mode=0o755)
    contents = package.read_bytes()
    write_file(ROOT / "manager.pyz", contents)
    write_file(ROOT / "releases" / f"{tag}.pyz", contents)
    write_file(ROOT / "confirmed", tag.encode())
    write_file(CONFIG, (json.dumps({"stations": list(dict.fromkeys(stations)), "port": port}, indent=2) + "\n").encode())
    with ZipFile(package) as archive:
        for unit in UNITS:
            write_file(UNIT_DIR / unit, archive.read(f"deploy/relay/{unit}"))

    # Enable only after the socket has bound. Staged files can be used to retry
    # a failed start without touching the old source service.
    systemctl("daemon-reload")
    systemctl("start", SERVICE)
    systemctl("enable", SERVICE)
    print(f"Set on the Station: SOUNDSIBLE_YT_PROXY=http://{relay_ip}:{port}")


def notify_ready() -> None:
    address = os.environ.get("NOTIFY_SOCKET")
    if address:
        if address.startswith("@"):
            address = "\0" + address[1:]
        with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as notifier:
            notifier.sendto(b"READY=1", address)


def run_relay() -> None:
    settings = config()
    serve(bind="auto", stations=settings["stations"], port=settings["port"], wait_sec=35, on_listening=notify_ready)


def read_tag(path: Path) -> str:
    tag = path.read_text().strip()
    version_parts(tag)
    return tag


def launch() -> None:
    trial = TRIAL.read_text().strip() if TRIAL.exists() else ""
    tag = trial if trial and trial != "rollback" else read_tag(ROOT / "confirmed")
    version_parts(tag)
    package = ROOT / "releases" / f"{tag}.pyz"
    os.execv(PYTHON, [PYTHON, "-I", str(package), "serve"])


def download(url: str) -> bytes:
    request = Request(url, headers={"User-Agent": "Soundsible-Relay-Updater"})
    with urlopen(request, timeout=20) as response:
        payload = response.read(MAX_DOWNLOAD + 1)
    if len(payload) > MAX_DOWNLOAD:
        raise ValueError("GitHub response exceeded the relay updater size limit")
    return payload


def latest_release() -> str | None:
    release = json.loads(download(f"https://api.github.com/repos/{REPOSITORY}/releases/latest"))
    if release.get("draft") or release.get("prerelease"):
        return None
    if not {ASSET, BUNDLE} <= {asset["name"] for asset in release.get("assets", [])}:
        return None
    tag = release["tag_name"]
    version_parts(tag)
    return tag


def stage_release(tag: str) -> None:
    base = f"https://github.com/{REPOSITORY}/releases/download/{tag}"
    with tempfile.TemporaryDirectory(dir=ROOT) as directory:
        package, bundle = Path(directory) / ASSET, Path(directory) / BUNDLE
        package.write_bytes(download(f"{base}/{ASSET}"))
        bundle.write_bytes(download(f"{base}/{BUNDLE}"))
        subprocess.run(
            ["gh", "attestation", "verify", str(package), "--bundle", str(bundle),
             "--repo", REPOSITORY, "--signer-workflow", SIGNER, "--source-ref", f"refs/tags/{tag}",
             "--deny-self-hosted-runners"],
            check=True, timeout=90,
        )
        if package_tag(package) != tag:
            raise ValueError(f"The verified relay package does not declare {tag}")
        write_file(ROOT / "releases" / f"{tag}.pyz", package.read_bytes())


def probe_command(settings: dict) -> list[str]:
    user, command = settings.get("probe_user"), settings.get("probe_command")
    if not isinstance(user, str) or not user or not isinstance(command, list) or not command or not all(
        isinstance(arg, str) and "\0" not in arg for arg in command
    ) or not Path(command[0]).is_absolute():
        raise ValueError("Set probe_user and an absolute probe_command argv in relay.json")
    from pwd import getpwnam

    if getpwnam(user).pw_uid == 0:
        raise ValueError("probe_user must be an unprivileged local user")
    return ["runuser", "-u", user, "--", *command]


def recover() -> None:
    if not TRIAL.exists():
        return
    # Keep the marker until systemd has started the confirmed version. If
    # recovery is interrupted after the write, launch still selects confirmed.
    write_file(TRIAL, b"rollback")
    systemctl("restart", SERVICE)
    TRIAL.unlink()


def activate(tag: str, probe: list[str]) -> None:
    write_file(TRIAL, tag.encode())
    try:
        systemctl("restart", SERVICE)
        subprocess.run(probe, check=True, timeout=90)
    except (OSError, subprocess.SubprocessError) as error:
        recover()
        write_file(ROOT / "rejected", tag.encode())
        raise RuntimeError(f"Relay trial {tag} failed ({type(error).__name__}); restored the confirmed release") from None
    write_file(ROOT / "confirmed", tag.encode())
    TRIAL.unlink()


def update() -> None:
    recover()
    probe = probe_command(config())
    current = read_tag(ROOT / "confirmed")
    tag = latest_release()
    if tag is None or version_parts(tag) <= version_parts(current):
        print(f"No newer stable relay release; running {current}")
        return
    rejected = ROOT / "rejected"
    if rejected.exists() and tag == read_tag(rejected):
        print(f"Relay release {tag} previously failed its trial; running {current}")
        return
    stage_release(tag)
    # A Station or upstream outage pre-existing the update should leave the
    # relay alone and allow a fresh attempt at the next scheduled check.
    subprocess.run(probe, check=True, timeout=90)
    activate(tag, probe)
    print(f"Confirmed Soundsible relay {tag}")


def run_maintenance(command: str) -> None:
    import fcntl

    with (ROOT / "update.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if command == "update":
            update()
        else:
            recover()


def main() -> int:
    logging.basicConfig(level=logging.INFO, format="%(levelname)s %(message)s")
    package = Path(sys.argv[0]).resolve()
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--version", action="store_true")
    commands = parser.add_subparsers(dest="command")
    installer = commands.add_parser("install")
    installer.add_argument("--station", action="append", required=True)
    installer.add_argument("--port", type=int, default=8888)
    for command in ("launch", "serve", "update", "recover"):
        commands.add_parser(command)
    args = parser.parse_args()
    if args.version:
        print(package_tag(package))
        return 0
    if args.command in {"install", "update", "recover"} and os.geteuid() != 0:
        parser.error("this command requires root")
    try:
        if args.command == "install":
            install(package, args.station, args.port)
        elif args.command == "launch":
            launch()
        elif args.command == "serve":
            run_relay()
        elif args.command in {"update", "recover"}:
            run_maintenance(args.command)
        else:
            parser.error("a command is required")
    except (BadZipFile, KeyError, OSError, RuntimeError, subprocess.SubprocessError, ValueError) as error:
        LOG.error("%s", error)
        return 1
    return 0
