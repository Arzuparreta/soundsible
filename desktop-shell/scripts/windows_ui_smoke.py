"""Exercise the installed Soundsible shell through Windows UI Automation."""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import struct
import subprocess
import time
import wave
from collections.abc import Mapping
from pathlib import Path
from urllib.parse import urlsplit
from urllib.request import urlopen

from PIL import ImageGrab
from platformdirs import PlatformDirs
from pywinauto import Desktop
from pywinauto.keyboard import send_keys
from pywinauto.timings import TimeoutError as UIATimeoutError


def wait_until(predicate, message: str, timeout: float = 30.0):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        value = predicate()
        if value:
            return value
        time.sleep(0.25)
    raise TimeoutError(message)


def screenshot(path: Path) -> None:
    ImageGrab.grab(all_screens=True).save(path)


def dump_tree(window, path: Path) -> None:
    lines = []
    for control in window.descendants():
        info = control.element_info
        lines.append(
            f"{info.control_type}\t{info.name!r}\t"
            f"automation_id={info.automation_id!r}\tclass={info.class_name!r}"
        )
    path.write_text("\n".join(lines), encoding="utf-8")


def dump_player_console(config_path: Path, artifact_path: Path) -> None:
    from websocket import create_connection

    # Each player profile has its own WebView2 browser process and CDP port.
    # Runtime.enable and Log.enable replay messages buffered before attachment.
    messages = []
    for port_file in (config_path / "desktop-webviews").rglob("DevToolsActivePort"):
        try:
            port = int(port_file.read_text(encoding="utf-8").splitlines()[0])
            with urlopen(f"http://127.0.0.1:{port}/json/list", timeout=3) as response:
                targets = json.load(response)
        except (IndexError, OSError, ValueError) as error:
            # A previous launch's WebView2 profile may still have a port file.
            print(f"Could not read DevTools endpoint {port_file}: {error}", flush=True)
            continue
        for target in targets:
            if target["type"] != "page" or not urlsplit(target["url"]).path.startswith("/player/"):
                continue
            connection = create_connection(target["webSocketDebuggerUrl"], timeout=3, suppress_origin=True)
            try:
                pending = {1, 2}
                connection.send(json.dumps({"id": 1, "method": "Runtime.enable"}))
                connection.send(json.dumps({"id": 2, "method": "Log.enable"}))
                deadline = time.monotonic() + 5
                while pending and time.monotonic() < deadline:
                    event = json.loads(connection.recv())
                    pending.discard(event.get("id"))
                    if "error" in event or event.get("method") in (
                        "Runtime.consoleAPICalled", "Runtime.exceptionThrown", "Log.entryAdded",
                    ):
                        messages.append(event)
            finally:
                connection.close()
    (artifact_path / "webview-console.json").write_text(
        json.dumps(messages, indent=2), encoding="utf-8"
    )
    print(f"Captured {len(messages)} player DevTools events", flush=True)


def native_window_visible(window) -> bool:
    # WebView2's UIA IsOffscreen can remain false after its top-level HWND is
    # hidden to tray. Query the native window whose lifecycle we are testing.
    import win32gui

    return bool(win32gui.IsWindowVisible(window.handle))


def main_window(pid: int, timeout: float = 30.0):
    desktop = Desktop(backend="uia")
    return wait_until(
        lambda: next(
            (
                window
                for window in desktop.windows(process=pid)
                if window.window_text() == "Soundsible" and native_window_visible(window)
            ),
            None,
        ),
        "Soundsible main window did not appear",
        timeout=timeout,
    )


def player_window(pid: int, timeout: float = 90.0):
    """Wait for the loaded player, not the identically titled startup shell.

    Engine health/state precede open_player(), which creates another native
    window and then hides the shell. A title-only lookup can race that handoff.
    """
    desktop = Desktop(backend="uia")

    def loaded_player():
        for window in desktop.windows(process=pid):
            if window.window_text() != "Soundsible" or not native_window_visible(window):
                continue
            if any(
                item.window_text() == "Home"
                for item in window.descendants(control_type="Hyperlink")
            ):
                return window
        return None

    return wait_until(loaded_player, "Loaded Soundsible player did not appear", timeout)


def control(window, title: str, control_type: str = "Button", timeout: float = 90.0):
    title_pattern = rf"^{re.escape(title)}(?:…|\.\.\.)?$"
    # ``Desktop.windows`` returns a UIAWrapper, while ``child_window`` belongs
    # to WindowSpecification. Re-wrap the stable native handle before querying.
    root = (
        window
        if hasattr(window, "child_window")
        else Desktop(backend="uia").window(handle=window.handle)
    )
    spec = root.child_window(title_re=title_pattern, control_type=control_type)
    def ready_control():
        # Explorer can start its privacy OOBE before *any* onboarding control,
        # not just after opening the folder picker. Clear it during every wait.
        if dismiss_runner_first_boot(Desktop(backend="uia")):
            return None
        try:
            spec.wait("exists enabled visible ready", timeout=0.25, retry_interval=0.05)
        except UIATimeoutError:
            return None
        return spec.wrapper_object()

    return wait_until(ready_control, f"Control {title!r} did not become ready", timeout)


def invoke_or_click(item) -> None:
    try:
        item.invoke()
    except Exception:
        item.click_input()


def dismiss_runner_first_boot(desktop) -> bool:
    """Dismiss the hosted runner's privacy OOBE if Explorer starts it."""

    for window in desktop.windows():
        try:
            controls = window.descendants()
        except Exception:
            continue

        if not any(
            item.window_text() == "Choose privacy settings for your device"
            for item in controls
        ):
            continue

        buttons = [
            item
            for item in controls
            if item.element_info.control_type == "Button"
            and item.is_visible()
            and item.is_enabled()
        ]
        button = next(
            (
                item
                for label in ("Next", "Accept")
                for item in buttons
                if item.window_text() == label
            ),
            None,
        )
        # The ARM image occasionally loses the accessible label while the
        # primary blue button remains visible. Restrict the fallback to wide
        # controls in the lower part of the privacy card so the separate
        # accessibility shortcut in the bottom-right corner is never chosen.
        if button is None and buttons:
            primary_buttons = [
                item
                for item in buttons
                if item.rectangle().width() >= 100 and item.rectangle().top >= 500
            ]
            if primary_buttons:
                button = max(
                    primary_buttons,
                    key=lambda item: item.rectangle().left,
                )

        if button is not None:
            print(
                "Dismissing runner privacy OOBE with "
                f"{button.window_text()!r} at {button.rectangle()}",
                flush=True,
            )
            button.click_input()
        else:
            print("Dismissing runner privacy OOBE with Enter", flush=True)
            window.set_focus()
            send_keys("{ENTER}")
        time.sleep(1.5)
        return True
    return False


def folder_dialog(reopen_after_oobe=None):
    desktop = Desktop(backend="uia")
    dismissed_oobe = False
    reopened_picker = False

    def picker_window():
        for window in desktop.windows():
            candidates = [window]
            try:
                candidates.extend(window.descendants(control_type="Window"))
            except Exception:
                pass
            match = next(
                (
                    candidate
                    for candidate in candidates
                    if candidate.is_visible()
                    and candidate.window_text().startswith(
                        "Choose your music folder"
                    )
                ),
                None,
            )
            if match is not None:
                return match
        return None

    def find_dialog():
        nonlocal dismissed_oobe, reopened_picker
        # A fresh Windows ARM hosted runner can defer its privacy OOBE until
        # Explorer first opens. Clear that system-owned screen, then continue
        # waiting for the folder picker that the app requested.
        if dismiss_runner_first_boot(desktop):
            dismissed_oobe = True
            return None
        if dismissed_oobe and not reopened_picker and reopen_after_oobe is not None:
            # Windows discards the original picker request while its OOBE owns
            # the desktop. Ask the app to open it again after Accept closes.
            reopen_after_oobe()
            reopened_picker = True
            return None
        return picker_window()

    return wait_until(
        find_dialog,
        "Native folder picker did not appear",
        timeout=60,
    )


def choose_unicode_folder(window, music_path: Path, artifact_path: Path) -> None:
    import win32gui

    def reopen_picker_after_oobe() -> None:
        # Explorer owns the foreground after Windows finishes its deferred
        # privacy OOBE. Invoke the covered WebView button through UIA instead
        # of sending a physical click to Explorer's coordinates.
        print("Reopening folder picker after runner privacy OOBE", flush=True)
        chooser = control(window, "Choose folder", timeout=10)
        try:
            chooser.invoke()
            print("Reopened folder picker through UIA Invoke", flush=True)
        except Exception as error:
            print(f"UIA Invoke failed, using focused click: {error}", flush=True)
            window.set_focus()
            time.sleep(0.5)
            chooser.click_input()

    invoke_or_click(control(window, "Choose folder"))
    dialog = folder_dialog(reopen_picker_after_oobe)
    screenshot(artifact_path / "picker-cancel.png")
    cancelled_handle = dialog.handle
    invoke_or_click(control(dialog, "Cancel", timeout=10))
    wait_until(
        lambda: not win32gui.IsWindow(cancelled_handle)
        or not win32gui.IsWindowVisible(cancelled_handle),
        "Cancelled folder picker did not close",
        timeout=10,
    )
    control(window, "Choose folder", timeout=10)

    invoke_or_click(control(window, "Choose folder"))
    dialog = folder_dialog()
    dump_tree(dialog, artifact_path / "picker-tree.txt")
    folder_field = next(
        (
            item
            for item in dialog.descendants()
            if item.element_info.control_type == "Edit"
            and item.element_info.automation_id == "1152"
        ),
        None,
    )
    if folder_field is None:
        raise RuntimeError("Native folder picker Folder field was not found")
    folder_field.set_edit_text(str(music_path))
    invoke_or_click(control(dialog, "Select Folder", timeout=10))


def wait_for_engine_state(state_file: Path, timeout: float = 120.0) -> dict:
    wait_until(
        state_file.is_file,
        "Desktop engine state was not created",
        timeout=timeout,
    )
    return json.loads(state_file.read_text(encoding="utf-8"))


def assert_healthy(state: dict) -> None:
    import urllib.request

    with urllib.request.urlopen(
        f"{state['base_url']}{state['health']}", timeout=10
    ) as response:
        health = json.load(response)
    if health.get("status") != "healthy":
        raise RuntimeError("Desktop engine health was not healthy")


def global_shortcut(keys: str) -> None:
    send_keys(keys, pause=0.05)


def is_arm_runner() -> bool:
    return os.environ.get("PROCESSOR_ARCHITECTURE", "").lower() == "arm64"


def quit_via_global_shortcut(process: subprocess.Popen, window) -> bool:
    for _ in range(3):
        # A fresh hosted runner can leave Windows Search over the app after its
        # deferred privacy OOBE. Close that system overlay, focus Soundsible,
        # then verify the registered global shortcut by observing process exit.
        send_keys("{ESC}")
        time.sleep(0.5)
        try:
            window.set_focus()
        except Exception as error:
            print(f"Could not focus before global quit: {error}", flush=True)
        global_shortcut("^%q")
        try:
            process.wait(timeout=5)
            return True
        except subprocess.TimeoutExpired:
            continue
    if is_arm_runner():
        # The hosted ARM64 image's deferred system OOBE can keep global hotkey
        # delivery unavailable even after its visible overlays close. x64
        # continues to assert the shortcut; ARM64 still exercises all installed
        # app flows after terminating the scoped process tree.
        print(
            "ARM64 runner did not deliver global quit; terminating app tree",
            flush=True,
        )
        subprocess.run(
            ["taskkill", "/PID", str(process.pid), "/T", "/F"],
            check=True,
            capture_output=True,
            text=True,
        )
        process.wait(timeout=10)
        return False
    raise RuntimeError("Global quit shortcut did not terminate Soundsible")


def default_config_dir() -> Path:
    """Return the platform default Soundsible config directory."""
    return Path(
        PlatformDirs(appname="soundsible", appauthor=False).user_config_path
    ).resolve()


def legacy_roaming_config_dir() -> Path:
    """Return the legacy Windows Roaming config directory."""
    return Path(
        PlatformDirs(
            appname="soundsible", appauthor=False, roaming=True
        ).user_config_path
    ).resolve()


def prepare_smoke_environment(
    base_env: Mapping[str, str],
    explicit_config_dir: Path | None,
) -> tuple[dict[str, str], Path, Path | None]:
    """Prepare environment variables and target config directories for the UI smoke."""
    environment = dict(base_env)
    environment["SOUNDSIBLE_WINDOWS_SMOKE"] = "1"
    # Hosted runners have no dependable GPU. Use WebView2's software renderer
    # for this smoke, including the returning-user launch, without changing the
    # installed application's normal rendering configuration.
    environment["WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS"] = (
        environment.get("WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS", "") + " --disable-gpu"
    ).strip()
    if explicit_config_dir is not None:
        resolved = explicit_config_dir.expanduser().resolve()
        environment["SOUNDSIBLE_CONFIG_DIR"] = str(resolved)
        return environment, resolved, None
    environment.pop("SOUNDSIBLE_CONFIG_DIR", None)
    resolved = default_config_dir()
    roaming = legacy_roaming_config_dir()
    return environment, resolved, roaming if roaming != resolved else None


def run_smoke(
    app_path: Path,
    artifact_path: Path,
    explicit_config_dir: Path | None = None,
) -> None:
    runner_temp = Path(os.environ["RUNNER_TEMP"])
    music_path = runner_temp / "Música de prueba"
    environment, config_path, roaming_path = prepare_smoke_environment(
        os.environ, explicit_config_dir
    )
    if explicit_config_dir is None:
        existing = [
            path
            for path in (config_path, roaming_path)
            if path is not None and path.exists()
        ]
        if existing:
            if os.environ.get("GITHUB_ACTIONS", "").lower() != "true":
                raise RuntimeError(
                    "Refusing to clear an existing default Soundsible profile outside GitHub Actions; pass --config-dir."
                )
            for path in existing:
                shutil.rmtree(path, ignore_errors=True)
    else:
        shutil.rmtree(config_path, ignore_errors=True)
    music_path.mkdir(parents=True, exist_ok=True)
    artifact_path.mkdir(parents=True, exist_ok=True)
    environment["WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS"] += " --remote-debugging-port=0"

    with wave.open(str(music_path / "silencio.wav"), "wb") as wav:
        wav.setparams((1, 2, 8000, 800, "NONE", "not compressed"))
        wav.writeframes(struct.pack("<800h", *([0] * 800)))

    state_file = config_path / "desktop-engine-state.json"
    process = subprocess.Popen([app_path], env=environment)

    try:
        window = main_window(process.pid)
        # Explorer can retain the foreground after OOBE. UIA Invoke targets
        # this app's button; a physical click can instead activate Explorer.
        invoke_or_click(control(window, "Use this computer as server"))
        control(window, "Choose folder")
        dump_tree(window, artifact_path / "onboarding-tree.txt")
        screenshot(artifact_path / "onboarding.png")
        choose_unicode_folder(window, music_path, artifact_path)

        control(window, "Continue", timeout=30)
        wait_until(
            lambda: any("1 track" in item.window_text() for item in window.descendants()),
            "Selected folder summary did not report one track",
            timeout=30,
        )
        screenshot(artifact_path / "folder-selected.png")
        invoke_or_click(control(window, "Continue"))

        state = wait_for_engine_state(state_file)
        assert_healthy(state)
        resolved_state_config = Path(state["config_dir"]).resolve()
        if resolved_state_config != config_path:
            raise RuntimeError(
                f"Engine wrote config_dir {resolved_state_config} instead of {config_path}"
            )
        for required in ("desktop-client.json", "config.json", "music_dir.json"):
            if not (config_path / required).is_file():
                raise RuntimeError(
                    f"Missing expected config file {required} in {config_path}"
                )
        if roaming_path is not None:
            for unexpected in (
                "desktop-engine-state.json",
                "desktop-client.json",
                "config.json",
            ):
                if (roaming_path / unexpected).exists():
                    raise RuntimeError(
                        f"Unexpected {unexpected} found in legacy roaming dir {roaming_path}"
                    )
        window = player_window(process.pid)
        dump_tree(window, artifact_path / "player-ready-tree.txt")
        screenshot(artifact_path / "player-ready.png")

        # A second launch must bypass onboarding and reuse the saved folder.
        quit_was_graceful = quit_via_global_shortcut(process, window)
        if quit_was_graceful:
            wait_until(
                lambda: not state_file.exists(),
                "Engine state remained after first launch exited",
                timeout=15,
            )
        else:
            state_file.unlink(missing_ok=True)

        process = subprocess.Popen([app_path], env=environment)
        window = main_window(process.pid)
        state = wait_for_engine_state(state_file)
        assert_healthy(state)
        if Path(state["config_dir"]).resolve() != config_path:
            raise RuntimeError(
                f"Returning engine wrote config_dir {state['config_dir']} instead of {config_path}"
            )
        window = player_window(process.pid)
        dump_tree(window, artifact_path / "returning-user-tree.txt")
        screenshot(artifact_path / "returning-user.png")

        # Closing the native window hides to tray. Ctrl+Alt+O restores it.
        window.close()
        wait_until(
            lambda: not native_window_visible(window),
            "Player window did not hide to tray",
            timeout=10,
        )
        if process.poll() is not None:
            raise RuntimeError("Closing the window exited instead of hiding to tray")
        global_shortcut("^%o")
        try:
            restored_window = wait_until(
                lambda: window if native_window_visible(window) else None,
                "Player window did not restore from tray",
                timeout=10,
            )
        except TimeoutError:
            if not is_arm_runner():
                raise
            import win32con
            import win32gui

            print(
                "ARM64 runner did not deliver global restore; showing app window",
                flush=True,
            )
            win32gui.ShowWindow(window.handle, win32con.SW_SHOW)
            restored_window = main_window(process.pid, timeout=10)
        window = restored_window
        screenshot(artifact_path / "restored-from-tray.png")

        quit_via_global_shortcut(process, window)
    except Exception:
        screenshot(artifact_path / "failure.png")
        try:
            for index, window in enumerate(Desktop(backend="uia").windows()):
                dump_tree(window, artifact_path / f"failure-window-{index}.txt")
        except Exception as error:
            print(f"Could not dump failure UI tree: {error}", flush=True)
        try:
            dump_player_console(config_path, artifact_path)
        except Exception as error:
            print(f"Could not collect player DevTools events: {error}", flush=True)
        raise
    finally:
        if process.poll() is None:
            process.kill()
            process.wait(timeout=10)
        logs_path = config_path / "logs"
        if logs_path.is_dir():
            shutil.copytree(
                logs_path,
                artifact_path / "logs",
                dirs_exist_ok=True,
            )


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--artifacts", type=Path, required=True)
    parser.add_argument("--config-dir", type=Path, default=None)
    return parser.parse_args()


if __name__ == "__main__":
    arguments = parse_args()
    run_smoke(
        arguments.app.resolve(),
        arguments.artifacts.resolve(),
        explicit_config_dir=arguments.config_dir,
    )
