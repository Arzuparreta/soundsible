#!/usr/bin/env python3
"""Build the Android development shell without touching the engine's UI bundle."""

from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import time
from urllib.request import urlopen
import ssl

ROOT = Path(__file__).resolve().parents[1]
ANDROID = ROOT / "android"
UI = ROOT / "ui_web"
# Internal plain-HTTP port of the engine behind the 5099 TLS proxy.
TLS_UPSTREAM = 15099


def run(*args: str, cwd: Path = ROOT, capture: bool = False) -> str:
    result = subprocess.run(args, cwd=cwd, check=True, text=True, stdout=subprocess.PIPE if capture else None)
    return result.stdout.strip() if capture else ""


def tool(name: str) -> str:
    found = shutil.which(name)
    if not found:
        raise RuntimeError(f"{name} is missing; see docs/internal/ANDROID.md")
    return found


def sdk() -> Path:
    location = os.getenv("ANDROID_HOME") or os.getenv("ANDROID_SDK_ROOT")
    if not location:
        raise RuntimeError("Set ANDROID_HOME to your Android SDK; see docs/internal/ANDROID.md")
    return Path(location).expanduser().resolve()


def doctor() -> None:
    for name in ("node", "npm", "java"):
        print(f"{name}: {tool(name)}")
    java = subprocess.run([tool("java"), "-version"], capture_output=True, text=True, check=True)
    if not re.search(r'version "21(?:\.|\")', java.stderr + java.stdout):
        raise RuntimeError("Use JDK 21 (JAVA_HOME and PATH), not the system's default JDK")
    for relative in ("platform-tools/adb", "platforms/android-37.0/android.jar", "build-tools/36.0.0"):
        if not (sdk() / relative).exists():
            raise RuntimeError(f"Missing SDK component: {relative}; see docs/internal/ANDROID.md")
    if not (UI / "node_modules/@capacitor/cli").is_dir():
        raise RuntimeError("Run npm ci in ui_web first")
    print(f"SDK: {sdk()}")


def prepare(*, channel: str = "development", version_code: int | None = None, standalone: bool = False) -> None:
    from android_webrtc import prepare_webrtc
    prepare_webrtc(ROOT)
    version = run(sys.executable, "scripts/version_sync.py", "--print", capture=True)
    revision = run("git", "rev-parse", "HEAD", capture=True)
    dirty = bool(run("git", "status", "--porcelain", capture=True))
    # Development build counter only. Public versionCode allocation is a
    # separate release gate; counters from different workflows cannot be mixed.
    if channel not in ("development", "alpha"):
        raise RuntimeError("Unsupported Android channel")
    if channel != "development" and (dirty or version_code is None):
        raise RuntimeError("Public Android builds require clean sources and an allocated versionCode")
    code = version_code if version_code is not None else int(os.getenv("SOUNDSIBLE_ANDROID_BUILD_NUMBER", "1"))
    if not 0 < code <= 2_100_000_000:
        raise RuntimeError("SOUNDSIBLE_ANDROID_BUILD_NUMBER must be a positive Android build code")
    (ANDROID / "build-info.json").write_text(
        json.dumps(
            {
                "version": version,
                "version_code": code,
                "source_revision": revision,
                "dirty": dirty,
                "channel": channel,
                "standalone": standalone,
            },
            indent=2,
        )
        + "\n",
        encoding="utf-8",
    )
    run(tool("npm"), "exec", "--", "vite", "build", "--config", "vite.android.config.ts", cwd=UI)
    run(sys.executable, "scripts/check_android_webview.py")
    run(tool("npm"), "exec", "--", "cap", "sync", "android", cwd=UI)


#: Set by CI when `assemble` was started in the background before the emulator
#: booted: the file its exit status is written to. Gradle must not run twice
#: at once on one project, and the connected tests find its APKs up to date.
PREBUILD_STATUS = "SOUNDSIBLE_ANDROID_PREBUILD_STATUS"
PREBUILD_TIMEOUT = 30 * 60
#: Fixture TLS material written before that compile: the debug build trusts its
#: CA, so integration must serve the same one instead of generating another.
FIXTURE_TLS = "SOUNDSIBLE_ANDROID_FIXTURE_TLS"
CERTIFICATE_RESOURCE = ANDROID / "app/src/debug/res/raw/android_fixture_ca.pem"
POLICY_RESOURCE = ANDROID / "app/src/debug/res/xml/network_security_config.xml"


def wait_for_prebuild() -> None:
    status = os.environ.pop(PREBUILD_STATUS, "")
    if not status:
        return
    path = Path(status)
    deadline = time.monotonic() + PREBUILD_TIMEOUT
    print("Waiting for the background APK compile", flush=True)
    while not path.exists():
        if time.monotonic() >= deadline:
            raise RuntimeError(f"Background APK compile did not finish; see {path.with_suffix('.log')}")
        time.sleep(1)
    if path.read_text().strip() != "0":
        log = path.with_suffix(".log")
        if log.exists():
            print(log.read_text(errors="replace")[-6000:], file=sys.stderr, flush=True)
        raise RuntimeError(f"Background APK compile failed; see {log}")


def gradle(*tasks: str) -> None:
    doctor()
    wait_for_prebuild()
    wrapper = ANDROID / ("gradlew.bat" if os.name == "nt" else "gradlew")
    run(str(wrapper), "--no-daemon", *tasks, cwd=ANDROID)


def build_standalone() -> None:
    prepare(standalone=True)
    gradle("-PsoundsibleStandalone=true", ":app:assembleDebug", ":app:lintDebug")
    apk = ANDROID / "app/build/outputs/apk/debug/app-debug.apk"
    aapt = sdk() / "build-tools/36.0.0" / ("aapt.exe" if os.name == "nt" else "aapt")
    manifest = run(str(aapt), "dump", "badging", str(apk), capture=True)
    if "package: name='com.soundsible.android.standalone.dev'" not in manifest:
        raise RuntimeError("Standalone APK must have an independent package ID")
    if any(f"name='android.permission.{permission}'" in manifest for permission in ("INTERNET", "CAMERA", "ACCESS_NETWORK_STATE")):
        raise RuntimeError("Standalone APK declares a connected-client permission")
    artifact = ANDROID / "app/build/outputs/standalone/Soundsible-Android-Standalone-Dev.apk"
    artifact.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(apk, artifact)
    print(artifact)


def write_fixture_trust(ca_path: Path) -> None:
    """Make the debug build trust ``ca_path`` (and nothing else extra)."""
    CERTIFICATE_RESOURCE.parent.mkdir(parents=True, exist_ok=True)
    POLICY_RESOURCE.parent.mkdir(parents=True, exist_ok=True)
    CERTIFICATE_RESOURCE.write_bytes(ca_path.read_bytes())
    POLICY_RESOURCE.write_text(
        (ANDROID / "app/src/main/res/xml/network_security_config.xml")
        .read_text()
        .replace(
            "</network-security-config>",
            '<debug-overrides><trust-anchors><certificates src="@raw/android_fixture_ca" /></trust-anchors></debug-overrides></network-security-config>',
        )
    )


def fixture_tls(directory: Path) -> None:
    """Write fixture TLS material and the debug trust for it before compiling.

    CI compiles the test APKs while the emulator boots. The trust resources
    are inputs of that build, so they must exist first, and integration then
    serves the same CA (FIXTURE_TLS) instead of creating its own.
    """
    from android_test_tls import create_fixture_tls

    if CERTIFICATE_RESOURCE.exists() or POLICY_RESOURCE.exists():
        raise RuntimeError("Temporary TLS test resources already exist; inspect/remove them before integration")
    directory.mkdir(parents=True, exist_ok=True)
    ca_path, _certificate, _key = create_fixture_tls(directory)
    write_fixture_trust(ca_path)


def adb(*args: str, serial: str | None = None) -> None:
    binary = sdk() / "platform-tools" / ("adb.exe" if os.name == "nt" else "adb")
    run(str(binary), *(["-s", serial] if serial else []), *args)


def require_emulator(serial: str, *, timeout: float = 30) -> None:
    """Verify the selected disposable device despite a cold-boot ADB reconnect.

    Only transport failures are retried. A successful non-emulator response is
    rejected immediately, before any fixture, installation or test can run.
    """
    binary = sdk() / "platform-tools" / ("adb.exe" if os.name == "nt" else "adb")
    command = [str(binary), '-s', serial, 'shell', 'getprop', 'ro.kernel.qemu']
    deadline, last = time.monotonic() + timeout, 'device unavailable'
    attempt = 0
    while time.monotonic() < deadline:
        attempt += 1
        try:
            result = subprocess.run(command, capture_output=True, text=True,
                                    timeout=min(5, max(.01, deadline - time.monotonic())))
            if result.returncode == 0:
                if result.stdout.strip() == '1':
                    return
                raise RuntimeError(f'Device {serial} is not a verified emulator')
            last = (result.stderr + '\n' + result.stdout).strip()[-1000:] or f'exit {result.returncode}'
            lowered = last.lower()
            transient = result.returncode == 255 or any(marker in lowered for marker in
                ('device offline', 'error: closed', 'no devices/emulators found', 'not found'))
            if not transient or any(marker in lowered for marker in
                                    ('permission denied', 'securityexception', 'unauthorized')):
                raise RuntimeError(f'Cannot verify emulator {serial}: {last}')
        except subprocess.TimeoutExpired:
            last = 'ADB emulator probe timed out'
        print(f'Emulator identity not ready (attempt {attempt}): {last}', flush=True)
        time.sleep(min(.5, max(0, deadline - time.monotonic())))
    raise RuntimeError(f'Emulator verification deadline exceeded on {serial}: {last}')


def enable_fixture_network(serial: str, *, timeout: float = 30) -> None:
    """Cold boot can retire ADB after boot_completed but before svc is ready.

    Retry only this idempotent setup command, never instrumentation. Keep a
    total deadline and the last diagnostic instead of hiding a failed device.
    """
    binary = sdk() / "platform-tools" / ("adb.exe" if os.name == "nt" else "adb")
    command = [str(binary), '-s', serial, 'shell', 'svc', 'wifi', 'enable']
    deadline, last = time.monotonic() + timeout, 'device unavailable'
    attempt = 0
    while time.monotonic() < deadline:
        attempt += 1
        try:
            result = subprocess.run(command, capture_output=True, text=True,
                                    timeout=min(5, max(.01, deadline - time.monotonic())))
            if result.returncode == 0:
                return
            last = (result.stderr + '\n' + result.stdout).strip()[-1000:] or f'exit {result.returncode}'
            lowered = last.lower()
            transient = (result.returncode == 255 or any(marker in lowered for marker in
                         ('device offline', 'no devices/emulators found', 'not found',
                          "can't find service: wifi", 'deadobjectexception')))
            if not transient or any(marker in lowered for marker in ('permission denied', 'securityexception')):
                raise RuntimeError(f'Cannot enable fixture Wi-Fi on {serial}: {last}')
        except subprocess.TimeoutExpired:
            last = 'ADB setup command timed out'
        print(f'Fixture Wi-Fi setup not ready (attempt {attempt}): {last}', flush=True)
        time.sleep(min(.5, max(0, deadline - time.monotonic())))
    raise RuntimeError(f'Fixture Wi-Fi setup deadline exceeded on {serial}: {last}')


#: A freshly booted emulator drops its adb transport for a moment — CI has seen
#: it listed `offline` seconds after `sys.boot_completed` — so one reading of
#: `adb devices` can find no device at all.
DEVICE_SETTLE_SEC = 60


def _settled_devices(adb: str) -> list[str]:
    """The connected devices once none is `offline` or still connecting."""
    deadline = time.monotonic() + DEVICE_SETTLE_SEC
    while True:
        rows = [line.split() for line in run(adb, "devices", capture=True).splitlines()[1:] if line.strip()]
        settled = all(len(row) == 2 and row[1] == "device" for row in rows)
        if rows and settled or time.monotonic() >= deadline:
            return [row[0] for row in rows if len(row) == 2 and row[1] == "device"]
        time.sleep(1)


def integration(*, restart_only: bool = False, live_restart_only: bool = False, shard: tuple[int, int] | None = None,
                tls: str = "full") -> None:
    """Own three disposable engines and run real native account integration on an AVD.

    A shard runs one slice of the suite on its own emulator, so CI can run slices
    in parallel; scripts/android_shards.py decides which, by measured duration.
    ``tls="transport"`` leaves the TLS twins of feature tests to full-scope runs.
    Process-restart protocols and the clean distributable rebuild belong to
    shard 0 and the static job respectively.
    """
    import android_shards
    doctor()
    first = shard is None or shard[0] == 0
    test_filter = os.getenv("ORG_GRADLE_PROJECT_android.testInstrumentationRunnerArguments.class", "")
    if (restart_only or live_restart_only) and test_filter:
        raise RuntimeError("Restart protocol cannot be combined with a single-class instrumentation filter")
    binary = str(sdk() / "platform-tools/adb")
    devices = _settled_devices(binary)
    if len(devices) != 1:
        raise RuntimeError("Integration requires exactly one connected emulator and no other devices")
    require_emulator(devices[0])
    # AVD networking must be enabled for 10.0.2.2; offline startup has its own smoke run.
    enable_fixture_network(devices[0])
    from android_test_tls import create_fixture_tls

    processes: list[subprocess.Popen] = []
    live_fixture = None
    certificate_resource, policy_resource = CERTIFICATE_RESOURCE, POLICY_RESOURCE
    provisioned = Path(os.environ[FIXTURE_TLS]) if os.getenv(FIXTURE_TLS) else None
    if provisioned is not None:
        if not certificate_resource.exists() or certificate_resource.read_bytes() != (provisioned / "ca.pem").read_bytes():
            raise RuntimeError(f"{FIXTURE_TLS} is set, but the debug trust resources do not hold its CA")
    elif certificate_resource.exists() or policy_resource.exists():
        raise RuntimeError("Temporary TLS test resources already exist; inspect/remove them before integration")
    (ANDROID / "build").mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="soundsible-android-") as temporary:
        with (ANDROID / "build/fixture.log").open("w") as log:
            try:
                if provisioned is not None:
                    ca_path, certificate, key = (provisioned / name for name in ("ca.pem", "server.pem", "server-key.pem"))
                else:
                    ca_path, certificate, key = create_fixture_tls(Path(temporary))
                if not restart_only and (not test_filter or any(name in test_filter for name in ("LiveRelayTest", "LiveHostTest", "LiveListenerTest", "LiveUiTest", "LiveHandshakeTest", "LivePollingTest", "LiveResumeTest", "LiveRecoveryTest")) or os.environ.get("SOUNDSIBLE_ANDROID_LIVE_FIXTURE") == "1"):
                    from android_live_fixture import LiveFixture
                    live_fixture = LiveFixture(Path(temporary) / "live", ca_path, certificate, key, log)
                    live_fixture.start()
                if provisioned is None:
                    write_fixture_trust(ca_path)
                fixtures = ((5097, False),) if restart_only else ((5097, False), (5098, True), (5099, False))
                # Production engines serve plain HTTP behind a TLS proxy, so the
                # TLS fixture is a plain engine on TLS_UPSTREAM behind
                # android_tls_proxy.py on 5099; the engine never terminates TLS.
                for port in [port for port, _ in fixtures] + ([TLS_UPSTREAM] if not restart_only else []):
                    with socket.socket() as probe:
                        probe.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
                        try:
                            probe.bind(("127.0.0.1", port))
                        except OSError:
                            raise RuntimeError(
                                f"Fixture port {port} is occupied; stop the previous test fixture"
                            ) from None
                for port, passwordless in fixtures:
                    command = [
                        sys.executable,
                        str(ROOT / "scripts/android_fixture.py"),
                        "--root",
                        str(Path(temporary) / str(port)),
                        "--port",
                        str(TLS_UPSTREAM if port == 5099 else port),
                        "--run-id",
                        Path(temporary).name,
                    ]
                    fixture_format = os.environ.get("SOUNDSIBLE_ANDROID_FIXTURE_AUDIO_FORMAT", "wav")
                    if fixture_format not in ("wav", "flac"):
                        raise RuntimeError("Unsupported synthetic fixture audio format")
                    command.extend(("--audio-format", fixture_format))
                    if passwordless:
                        command.append("--passwordless")
                    # Import project modules independently of the caller's working directory.
                    environment = {**os.environ, "PYTHONPATH": str(ROOT)}
                    if live_fixture is not None:
                        environment.update(SOUNDSIBLE_ANDROID_LIVE_FIXTURE="1", SOUNDSIBLE_COMMUNITY_URL="https://10.0.2.2:28443", REQUESTS_CA_BUNDLE=str(ca_path), NO_PROXY="10.0.2.2,127.0.0.1,localhost")
                    process = subprocess.Popen(command, cwd=ROOT, env=environment, stdout=log, stderr=log)
                    processes.append(process)
                proxy = None
                if not restart_only:
                    proxy = subprocess.Popen(
                        [sys.executable, str(ROOT / "scripts/android_tls_proxy.py"), "--port", "5099",
                         "--upstream", str(TLS_UPSTREAM), "--cert", str(certificate), "--key", str(key)],
                        cwd=ROOT, stdout=log, stderr=log,
                    )
                    processes.append(proxy)
                # Each engine owns a separate database and port. Start all of them
                # before waiting, so unrelated bootstrap work does not serialize.
                for (port, _passwordless), process in zip(fixtures, processes[: len(fixtures)], strict=True):
                    # Includes synthetic audio encoding on a shared CI runner.
                    deadline = time.monotonic() + 240
                    while True:
                        if process.poll() is not None or (proxy is not None and proxy.poll() is not None):
                            raise RuntimeError(
                                "Fixture failed; see android/build/fixture.log and install requirements.txt"
                            )
                        try:
                            protocol = "https" if port == 5099 else "http"
                            trust = ssl.create_default_context(cafile=ca_path) if port == 5099 else None
                            with urlopen(
                                f"{protocol}://127.0.0.1:{port}/__fixture/ready/{Path(temporary).name}",
                                timeout=1,
                                context=trust,
                            ) as response:
                                if (
                                    response.status == 200
                                    and json.load(response).get("fixture") == Path(temporary).name
                                ):
                                    break
                        except OSError:
                            if time.monotonic() >= deadline:
                                raise RuntimeError("Fixture startup timed out; see android/build/fixture.log") from None
                            time.sleep(0.2)
                if not restart_only and not live_restart_only:
                    if test_filter:
                        selection = {"notClass": ",".join(map(android_shards.qualified, android_shards.PROTOCOL_CLASSES))}
                    elif shard:
                        selection = android_shards.runner_arguments(shard[0], shard[1], tls)
                    else:
                        selection = android_shards.runner_arguments(0, 1, tls)
                    gradle(
                        ":app:connectedDebugAndroidTest",
                        *(f"-Pandroid.testInstrumentationRunnerArguments.{key}={value}" for key, value in selection.items()),
                        "-Pandroid.testInstrumentationRunnerArguments.fixtureOrigin=http://10.0.2.2:5097",
                        "-Pandroid.testInstrumentationRunnerArguments.passwordlessOrigin=http://10.0.2.2:5098",
                        "-Pandroid.testInstrumentationRunnerArguments.tlsOrigin=https://10.0.2.2:5099",
                        "-Pandroid.testInstrumentationRunnerArguments.listener=com.soundsible.android.FixtureIsolationListener",
                    )
                    results = (
                        ANDROID / "build/integration-targeted" / re.sub(r"[^A-Za-z0-9_.-]", "_", test_filter)[:100]
                        if test_filter
                        else ANDROID / "build/integration-results"
                    )
                    # A focused retry must not replace the evidence of the full
                    # suite or its process-restart phases.
                    shutil.rmtree(results, ignore_errors=True)
                    shutil.copytree(ANDROID / "app/build/outputs/androidTest-results", results, dirs_exist_ok=True)
                if first and not os.getenv("ORG_GRADLE_PROJECT_android.testInstrumentationRunnerArguments.class"):
                    # connectedDebugAndroidTest uninstalls its target afterwards.
                    # Install once and invoke the runner directly so phase two
                    # observes process death rather than a fresh installation.
                    gradle(":app:assembleDebug", ":app:assembleDebugAndroidTest")
                    adb("install", "-r", str(ANDROID / "app/build/outputs/apk/debug/app-debug.apk"))
                    adb(
                        "install",
                        "-r",
                        str(ANDROID / "app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk"),
                    )
                    # These direct instrumentation phases do not use FixtureIsolationListener.
                    # Permission-choice acceptance has its own fresh-install tests;
                    # restart acceptance must not wait for an unanswered system dialog.
                    api_level = int(run(binary, "shell", "getprop", "ro.build.version.sdk", capture=True).strip())
                    if api_level >= 33:
                        adb("shell", "pm", "grant", "com.soundsible.android.dev", "android.permission.POST_NOTIFICATIONS")
                    metadata = json.loads((ANDROID / "build-info.json").read_text())
                    protocols = []
                    if not live_restart_only:
                        protocols.append(("OfflineRestartTest", "offlinePhase", ("prepare", "offline"), "restart"))
                    if not restart_only:
                        protocols.append(("LiveRestartTest", "livePhase", ("prepare", "resume"), "live-restart"))
                    for test_class, phase_key, phases, prefix in protocols:
                        for phase in phases:
                            if phase != "prepare":
                                adb("shell", "am", "force-stop", "com.soundsible.android.dev")
                            output = run(
                                binary,
                                "shell",
                                "am",
                                "instrument",
                                "-w",
                                "-e",
                                "class",
                                "com.soundsible.android." + test_class,
                                "-e",
                                phase_key,
                                phase,
                                "-e",
                                "fixtureOrigin",
                                "http://10.0.2.2:5097",
                                "-e",
                                "tlsOrigin",
                                "https://10.0.2.2:5099",
                                "-e",
                                "expectedVersion",
                                metadata["version"],
                                "com.soundsible.android.dev.test/androidx.test.runner.AndroidJUnitRunner",
                                capture=True,
                            )
                            root = "build/integration-live-restart" if live_restart_only else "build/integration-results"
                            result = ANDROID / f"{root}/{prefix}-{phase}"
                            shutil.rmtree(result, ignore_errors=True)
                            result.mkdir(parents=True)
                            (result / "instrumentation.txt").write_text(output)
                            print(output)
                            if not re.search(r"OK \(1 test\)", output) or "FAILURES!!!" in output:
                                raise RuntimeError(f"{test_class} phase {phase} failed; see {result}")
                            (result / "result.json").write_text(
                                json.dumps({"phase": phase, "tests": 1, "failures": 0, "errors": 0, "skipped": 0}, indent=2)
                                + "\n"
                            )
                if not restart_only and not live_restart_only:
                    for screenshot, target in (("soundsible-s1-library.png", "library.png"), ("soundsible-s2-program.png", "program.png")):
                        try:
                            adb("pull", f"/sdcard/Download/{screenshot}", str(ANDROID / "build" / target))
                        except subprocess.CalledProcessError:
                            # Another shard's test produces this screenshot.
                            if not shard and not test_filter:
                                raise
            finally:
                for process in processes:
                    process.terminate()
                for process in processes:
                    try:
                        process.wait(timeout=5)
                    except subprocess.TimeoutExpired:
                        process.kill()
                        process.wait()
                if live_fixture is not None:
                    live_fixture.close()
                certificate_resource.unlink(missing_ok=True)
                policy_resource.unlink(missing_ok=True)
    if shard:
        # The static job builds, lints and unit-tests the distributable APK.
        return
    # The distributed development APK is rebuilt without temporary test trust.
    gradle(":app:assembleDebug", ":app:assembleDebugAndroidTest", ":app:testDebugUnitTest", ":app:lintDebug")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=("doctor", "prepare", "build", "assemble", "fixture-tls", "install", "smoke",
                                            "integration", "standalone", "standalone-test"))
    parser.add_argument("--serial", help="adb device serial (or set ANDROID_SERIAL)")
    restart = parser.add_mutually_exclusive_group()
    restart.add_argument(
        "--offline-restart-only",
        action="store_true",
        help="integration: run only the prepare/force-stop/offline protocol; does not validate the main suite",
    )
    restart.add_argument("--live-restart-only", action="store_true",
                         help="integration: run only Live prepare/force-stop/resume on the isolated relay")
    parser.add_argument("--shard", metavar="INDEX/COUNT", help="integration: run one slice of the suite, e.g. 0/4")
    parser.add_argument("--tls", choices=("full", "transport"), default="full",
                        help="integration: 'transport' runs TLS twins only for transport classes "
                             "(scripts/android_shards.py); the default runs every one")
    parser.add_argument("--directory", type=Path, default=ANDROID / "build/fixture-tls",
                        help="fixture-tls: where to write the CA, server certificate and key")
    args = parser.parse_args()
    shard = None
    if args.shard:
        match = re.fullmatch(r"(\d+)/(\d+)", args.shard)
        if not match or not int(match[1]) < int(match[2]):
            parser.error("--shard must be INDEX/COUNT with INDEX < COUNT")
        shard = (int(match[1]), int(match[2]))
    if shard and (args.command != "integration" or args.offline_restart_only or args.live_restart_only):
        parser.error("--shard only applies to the full integration run")
    if args.tls != "full" and args.command != "integration":
        parser.error("--tls only applies to integration")
    if (args.offline_restart_only or args.live_restart_only) and args.command != "integration":
        parser.error("restart-only flags require integration")
    if args.serial:
        os.environ["ANDROID_SERIAL"] = args.serial
    try:
        if args.command == "doctor":
            doctor()
        elif args.command == "prepare":
            prepare()
        elif args.command == "build":
            prepare()
            gradle(":app:assembleDebug", ":app:assembleDebugAndroidTest", ":app:lintDebug")
        elif args.command == "standalone":
            build_standalone()
        elif args.command == "standalone-test":
            prepare(standalone=True)
            gradle("-PsoundsibleStandalone=true", ":app:connectedDebugAndroidTest",
                   "-Pandroid.testInstrumentationRunnerArguments.class=com.soundsible.android.StandaloneTest")
        elif args.command == "assemble":
            gradle(":app:assembleDebug", ":app:assembleDebugAndroidTest")
        elif args.command == "fixture-tls":
            fixture_tls(args.directory)
        elif args.command == "install":
            adb("install", "-r", str(ANDROID / "app/build/outputs/apk/debug/app-debug.apk"), serial=args.serial)
            adb(
                "shell",
                "am",
                "start",
                "-n",
                "com.soundsible.android.dev/com.soundsible.android.MainActivity",
                serial=args.serial,
            )
        elif args.command == "integration":
            integration(restart_only=args.offline_restart_only, live_restart_only=args.live_restart_only, shard=shard,
                        tls=args.tls)
        else:
            # Tests install/run the packaged APK and exercise App.getInfo through
            # the real bridge, including offline reopening and locale persistence.
            gradle(":app:connectedDebugAndroidTest",
                   "-Pandroid.testInstrumentationRunnerArguments.class=com.soundsible.android.StartupTest")
    except (OSError, ValueError, RuntimeError, subprocess.CalledProcessError) as error:
        print(f"Android: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
