"""CLI for the supported Soundsible residential relay topology."""

from __future__ import annotations

import argparse
import concurrent.futures
import errno
import getpass
import json
import os
from pathlib import Path
import re
import socket
import statistics
import subprocess
import sys
import time
from urllib.request import ProxyHandler, build_opener

from shared.main.live.relay_server import is_tailscale_ipv4, serve, wait_for_tailscale_ipv4

RELAY_UNIT = "soundsible-relay.service"
RELAY_UNIT_PATH = Path("/etc/systemd/system") / RELAY_UNIT

DEFAULT_PROBES = (
    "dQw4w9WgXcQ",
    "9bZkp7q19f0",
    "kJQP7kiw5Fk",
    "fJ9rUzIMcZQ",
    "CevxZvSJLk8",
)
PROBE_BYTES = 256 * 1024


def _parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="python3 run.py --relay", description="Soundsible VPS relay")
    sub = parser.add_subparsers(dest="command", required=True)

    serve_parser = sub.add_parser("serve", help="Run the restricted relay")
    serve_parser.add_argument("--station", action="append", required=True, help="Allowed Station Tailscale IPv4")
    serve_parser.add_argument("--bind", default="auto", help="Relay Tailscale IPv4, or auto")
    serve_parser.add_argument("--port", type=int, default=8888)
    serve_parser.add_argument("--wait-seconds", type=float, default=120)

    install = sub.add_parser("install", help="Install and start the Linux systemd service")
    install.add_argument("--station", action="append", required=True, help="Allowed Station Tailscale IPv4")
    install.add_argument("--port", type=int, default=8888)
    install.add_argument("--user", help="Linux service user; defaults to the invoking user")
    install.add_argument("--no-start", action="store_true")
    install.add_argument(
        "--force",
        action="store_true",
        help="Overwrite an existing unit file that differs from the one we would write",
    )

    sub.add_parser("status", help="Show systemd status and relay health")

    verify = sub.add_parser("verify", help="Benchmark resolution and Range transfer through a relay")
    verify.add_argument("--proxy", required=True, help="Relay URL, e.g. http://100.x.y.z:8888")
    verify.add_argument("--video-id", action="append", dest="video_ids")
    verify.add_argument("--json", action="store_true")
    verify.add_argument("--concurrency", type=int, default=4)

    probe = sub.add_parser("probe", help="Check relay health and transfer fresh media from a Station")
    probe.add_argument("--proxy", default=os.environ.get("SOUNDSIBLE_YT_PROXY"),
                       required=not os.environ.get("SOUNDSIBLE_YT_PROXY"))
    probe.add_argument("--video-id", action="append", dest="video_ids")
    return parser


def _unit_text(*, repo_root: Path, user: str, stations: list[str], port: int) -> str:
    station_args = " ".join(f"--station {station}" for station in stations)
    command = (
        f"/usr/bin/python3 run.py --relay serve {station_args} "
        f"--bind auto --port {port} --wait-seconds 120"
    )
    return f"""[Unit]
Description=Soundsible residential YouTube relay
Wants=network-online.target tailscaled.service
After=network-online.target tailscaled.service

[Service]
Type=simple
User={user}
WorkingDirectory={repo_root}
ExecStart={command}
Restart=on-failure
RestartSec=5
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ProtectHome=read-only
UMask=0077
TasksMax=256

[Install]
WantedBy=multi-user.target
"""


def _systemd_available() -> bool:
    return os.name == "posix" and Path("/run/systemd/system").exists()


def _unit_is_active(unit: str = RELAY_UNIT) -> bool:
    return subprocess.run(["systemctl", "is-active", "--quiet", unit]).returncode == 0


def installed_port(unit_path: Path | None = None) -> int | None:
    """Return the port the currently installed relay unit serves on, if any."""
    try:
        match = re.search(r"--port (\d+)", (unit_path or RELAY_UNIT_PATH).read_text(encoding="utf-8"))
    except OSError:
        return None
    return int(match.group(1)) if match else None


def describe_listener(port: int) -> str | None:
    """Describe whatever already listens on the port, or None when it is free.

    Binding the wildcard address fails when any interface-specific socket holds
    the port, which is what the relay would hit at startup after we handed it a
    port somebody else already owns.
    """
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as probe:
        try:
            probe.bind(("0.0.0.0", port))
        except OSError as exc:
            # Only a genuine address clash means somebody owns the port; any
            # other bind failure is a different problem and reporting it as a
            # conflict would send the user chasing the wrong thing.
            if exc.errno != errno.EADDRINUSE:
                return None
        else:
            return None
    try:
        result = subprocess.run(
            ["ss", "-ltnp", f"sport = :{port}"], text=True, capture_output=True, timeout=5
        )
    except (OSError, subprocess.SubprocessError):
        return "another process"
    names = sorted(set(re.findall(r'users:\(\("([^"]+)"', result.stdout)))
    return ", ".join(names) if names else "another process"


def _install(args: argparse.Namespace) -> int:
    if not _systemd_available():
        print("Relay service installation currently supports Linux systemd only.", file=sys.stderr)
        return 2
    if os.geteuid() != 0:
        print("Run relay installation with sudo.", file=sys.stderr)
        return 2
    stations = list(dict.fromkeys(args.station))
    if not all(is_tailscale_ipv4(station) for station in stations):
        print("Every --station value must be a Tailscale IPv4 address.", file=sys.stderr)
        return 2
    if not 1024 <= args.port <= 65535:
        print("Relay port must be between 1024 and 65535.", file=sys.stderr)
        return 2
    user = args.user or os.getenv("SUDO_USER") or getpass.getuser()
    repo_root = Path(__file__).resolve().parents[3]
    unit_text = _unit_text(repo_root=repo_root, user=user, stations=stations, port=args.port)

    # Everything below inspects the machine before we write to it: a relay that
    # claims a port or a unit file somebody else owns is the failure we are
    # trying not to ship.
    if RELAY_UNIT_PATH.exists() and not args.force:
        try:
            current = RELAY_UNIT_PATH.read_text(encoding="utf-8")
        except OSError as exc:
            print(f"Cannot read {RELAY_UNIT_PATH}: {exc}", file=sys.stderr)
            return 2
        if current != unit_text:
            print(f"{RELAY_UNIT_PATH} already exists and differs from this install.", file=sys.stderr)
            print("Review it, then re-run with --force to replace it.", file=sys.stderr)
            return 2

    # A port held by our own already-running relay is a reinstall, not a clash.
    reinstalling = _unit_is_active() and installed_port() == args.port
    listener = None if reinstalling else describe_listener(args.port)
    if listener:
        print(f"Port {args.port} is already in use by {listener}.", file=sys.stderr)
        print("Pick a free port with --port, or stop that service first.", file=sys.stderr)
        return 2

    RELAY_UNIT_PATH.write_text(unit_text, encoding="utf-8")
    RELAY_UNIT_PATH.chmod(0o644)
    subprocess.run(["systemctl", "daemon-reload"], check=True)
    subprocess.run(["systemctl", "enable", RELAY_UNIT], check=True)
    if not args.no_start:
        subprocess.run(["systemctl", "restart", RELAY_UNIT], check=True)
    relay_ip = wait_for_tailscale_ipv4(10)
    print(f"Installed {RELAY_UNIT}")
    print(f"Set on the Station: SOUNDSIBLE_YT_PROXY=http://{relay_ip}:{args.port}")
    return 0


def _status() -> int:
    result = subprocess.run(
        ["systemctl", "show", RELAY_UNIT, "--property=ActiveState,SubState,NRestarts"],
        text=True,
        capture_output=True,
    )
    print(result.stdout.strip() or result.stderr.strip())
    return 0 if result.returncode == 0 and "ActiveState=active" in result.stdout else 1


def _resolve_probe(proxy: str, video_id: str) -> dict:
    try:
        import yt_dlp
    except ImportError as exc:
        return {"video_id": video_id, "status": "dependency_error", "error": str(exc)}
    from shared.downloader.youtube.ytdlp import js_runtimes

    opts = {
        "quiet": True,
        "no_warnings": True,
        "skip_download": True,
        "format": "bestaudio/best",
        "socket_timeout": 15,
        "proxy": proxy,
        "extractor_args": {"youtube": {"player_client": ["default", "android", "ios"]}},
    }
    runtimes = js_runtimes()
    if runtimes:
        opts["js_runtimes"] = runtimes
    started = time.monotonic()
    try:
        with yt_dlp.YoutubeDL(opts) as ydl:
            info = ydl.extract_info(f"https://www.youtube.com/watch?v={video_id}", download=False)
        stream_url = info.get("url") if isinstance(info, dict) else None
        if not stream_url:
            raise RuntimeError("no stream URL")
        return {
            "video_id": video_id,
            "status": "ok",
            "resolve_ms": round((time.monotonic() - started) * 1000),
            "_stream_url": stream_url,
        }
    except Exception as exc:
        return {
            "video_id": video_id,
            "status": "failed",
            "elapsed_ms": round((time.monotonic() - started) * 1000),
            "error": type(exc).__name__,
        }


def _transfer_probe(proxy: str, probe: dict, *, require_range: bool = False) -> dict:
    import requests

    started = time.monotonic()
    received = 0
    try:
        with requests.Session() as session:
            session.trust_env = False
            with session.get(
                probe["_stream_url"],
                stream=True,
                headers={"Range": f"bytes=0-{PROBE_BYTES - 1}"},
                proxies={"http": proxy, "https": proxy},
                timeout=(5, 20),
            ) as response:
                headers_at = time.monotonic()
                response.raise_for_status()
                if require_range and (
                    response.status_code != 206
                    or not response.headers.get("Content-Range", "").startswith(f"bytes 0-{PROBE_BYTES - 1}/")
                ):
                    raise ValueError("unexpected media Range response")
                for chunk in response.iter_content(65536):
                    received += len(chunk)
                    if received >= PROBE_BYTES:
                        break
                if require_range and received != PROBE_BYTES:
                    raise ValueError("incomplete media Range response")
        ended = time.monotonic()
        return {
            **probe,
            "first_headers_ms": round((headers_at - started) * 1000),
            "first_256k_ms": round((ended - headers_at) * 1000),
            "bytes": received,
        }
    except Exception as exc:
        return {
            "video_id": probe["video_id"],
            "status": "failed",
            "resolve_ms": probe["resolve_ms"],
            "error": type(exc).__name__,
            "elapsed_ms": round((time.monotonic() - started) * 1000),
        }


def _percentile(values: list[int], ratio: float) -> int | None:
    if not values:
        return None
    ordered = sorted(values)
    return ordered[min(len(ordered) - 1, round((len(ordered) - 1) * ratio))]


def _relay_health(proxy: str) -> dict:
    with build_opener(ProxyHandler({})).open(f"{proxy}/healthz", timeout=5) as response:
        health = json.load(response)
    if not isinstance(health, dict) or health.get("status") != "healthy" or health.get("version") != 1:
        raise ValueError("unsupported relay health response")
    return health


def _probe(args: argparse.Namespace) -> int:
    proxy = args.proxy.rstrip("/")
    try:
        _relay_health(proxy)
    except (OSError, ValueError) as exc:
        print(f"Relay health failed: {type(exc).__name__}", file=sys.stderr)
        return 1
    for video_id in args.video_ids or (DEFAULT_PROBES[0], DEFAULT_PROBES[3]):
        resolved = _resolve_probe(proxy, video_id)
        if resolved["status"] == "ok":
            result = _transfer_probe(proxy, resolved, require_range=True)
            if result["status"] == "ok":
                print(f"Relay healthy; transferred {result['bytes']} media bytes")
                return 0
    print("Relay responded but no media probe succeeded", file=sys.stderr)
    return 1


def _verify(args: argparse.Namespace) -> int:
    proxy = args.proxy.rstrip("/")
    try:
        health = _relay_health(proxy)
    except Exception as exc:
        report = {"status": "failed", "health": {"status": "failed", "error": type(exc).__name__}}
        print(json.dumps(report, indent=2) if args.json else f"Relay health failed: {type(exc).__name__}")
        return 1
    video_ids = list(dict.fromkeys(args.video_ids or DEFAULT_PROBES))
    # Resolution represents the latency-critical active click and is measured
    # without synthetic extractor contention. Transfer capacity is a separate
    # concurrent gate using the already-resolved URLs.
    resolved = [_resolve_probe(proxy, video_id) for video_id in video_ids]
    resolvable = [probe for probe in resolved if probe["status"] == "ok"]
    with concurrent.futures.ThreadPoolExecutor(max_workers=max(1, min(8, args.concurrency))) as pool:
        transferred = list(pool.map(lambda probe: _transfer_probe(proxy, probe), resolvable))
    transferred_by_id = {probe["video_id"]: probe for probe in transferred}
    probes = [
        transferred_by_id.get(probe["video_id"], probe)
        for probe in resolved
    ]
    for probe in probes:
        probe.pop("_stream_url", None)
    good = [probe for probe in probes if probe["status"] == "ok"]
    resolve_p95 = _percentile([row["resolve_ms"] for row in good], 0.95)
    first_256k_p95 = _percentile(
        [row["first_headers_ms"] + row["first_256k_ms"] for row in good],
        0.95,
    )
    aggregate_mbps = round(
        sum((row["bytes"] * 8) / max(1, row["first_headers_ms"] + row["first_256k_ms"]) / 1000 for row in good),
        2,
    )
    gates = {
        "all_probes": len(good) == len(video_ids),
        "resolve_p95_ms": resolve_p95 is not None and resolve_p95 <= 3500,
        "first_256k_p95_ms": first_256k_p95 is not None and first_256k_p95 <= 1000,
        "aggregate_mbps": aggregate_mbps >= 4,
    }
    report = {
        "status": "passed" if all(gates.values()) else "failed",
        "health": health,
        "probes": probes,
        "gates": gates,
        "summary": {
            "successful": len(good),
            "total": len(video_ids),
            "resolve_p50_ms": round(statistics.median([row["resolve_ms"] for row in good])) if good else None,
            "resolve_p95_ms": resolve_p95,
            "first_256k_p95_ms": first_256k_p95,
            "aggregate_mbps": aggregate_mbps,
        },
    }
    if args.json:
        print(json.dumps(report, indent=2, sort_keys=True))
    else:
        summary = report["summary"]
        print(
            f"Relay {report['status']}: {summary['successful']}/{summary['total']} probes, "
            f"resolve p95={summary['resolve_p95_ms']}ms, first 256KiB p95={summary['first_256k_p95_ms']}ms, "
            f"aggregate={summary['aggregate_mbps']}Mbps"
        )
    return 0 if report["status"] == "passed" else 1


def main(argv: list[str] | None = None) -> int:
    args = _parser().parse_args(argv)
    if args.command == "serve":
        logging_level = os.getenv("SOUNDSIBLE_RELAY_LOG_LEVEL", "INFO").upper()
        import logging

        logging.basicConfig(level=getattr(logging, logging_level, logging.INFO), format="%(asctime)s %(levelname)s %(message)s")
        try:
            serve(bind=args.bind, port=args.port, stations=args.station, wait_sec=args.wait_seconds)
        except KeyboardInterrupt:
            return 0
        return 0
    if args.command == "install":
        return _install(args)
    if args.command == "status":
        return _status()
    if args.command == "verify":
        return _verify(args)
    if args.command == "probe":
        return _probe(args)
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
