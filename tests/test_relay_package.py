from pathlib import Path
import subprocess
import sys
from unittest.mock import Mock
from zipfile import ZipFile

import pytest

from deploy.relay import manager
from scripts.build_relay_package import build
from shared.version import VERSION

pytestmark = pytest.mark.skipif(sys.platform != "linux", reason="Linux systemd relay package")

CURRENT = f"v{VERSION.split('-', 1)[0]}"
MAJOR, MINOR, PATCH = manager.version_parts(CURRENT)
NEXT = f"v{MAJOR}.{MINOR}.{PATCH + 1}"


@pytest.fixture
def state(tmp_path, monkeypatch):
    root, trial = tmp_path / "relay", tmp_path / "trial"
    root.mkdir()
    (root / "releases").mkdir()
    (root / "confirmed").write_text(CURRENT)
    monkeypatch.setattr(manager, "ROOT", root)
    monkeypatch.setattr(manager, "TRIAL", trial)
    return root, trial


def test_zipapp_runs_without_source_checkout_or_site_packages(tmp_path):
    package = tmp_path / manager.ASSET
    build(package)
    result = subprocess.run(
        [sys.executable, "-IS", str(package), "--version"], cwd=tmp_path, check=True, capture_output=True, text=True,
    )
    assert result.stdout.strip() == f"v{VERSION}"
    with ZipFile(package) as archive:
        assert all(f"deploy/relay/{unit}" in archive.namelist() for unit in manager.UNITS)
        assert b"Type=notify" in archive.read(f"deploy/relay/{manager.SERVICE}")
        assert b"ExecStopPost=" in archive.read(f"deploy/relay/{manager.UPDATE}.service")


@pytest.mark.parametrize("failure", [None, "restart", "probe"])
def test_trial_confirm_or_rollback(state, monkeypatch, failure):
    root, trial = state
    calls = []

    def restart(*args):
        assert args == ("restart", manager.SERVICE)
        calls.append(trial.read_text())
        if failure == "restart" and len(calls) == 1:
            raise subprocess.CalledProcessError(1, args)

    def probe(*args, **kwargs):
        assert trial.read_text() == NEXT
        assert (root / "confirmed").read_text() == CURRENT
        if failure == "probe":
            raise subprocess.TimeoutExpired(args, 90)

    monkeypatch.setattr(manager, "systemctl", restart)
    monkeypatch.setattr(manager.subprocess, "run", probe)
    if failure:
        with pytest.raises(RuntimeError, match="restored"):
            manager.activate(NEXT, ["probe"])
        assert calls == [NEXT, "rollback"]
        assert (root / "confirmed").read_text() == CURRENT
        assert (root / "rejected").read_text() == NEXT
    else:
        manager.activate(NEXT, ["probe"])
        assert calls == [NEXT]
        assert (root / "confirmed").read_text() == NEXT
    assert not trial.exists()


@pytest.mark.parametrize("interrupted_at", [NEXT, "rollback"])
def test_recovery_after_interruption_keeps_confirmed_release(state, monkeypatch, interrupted_at):
    root, trial = state
    trial.write_text(interrupted_at)
    selected = Mock()
    monkeypatch.setattr(manager.os, "execv", selected)

    def restart(*args):
        manager.launch()

    monkeypatch.setattr(manager, "systemctl", restart)
    manager.recover()
    selected.assert_called_once_with(
        manager.PYTHON, [manager.PYTHON, "-I", str(root / "releases" / f"{CURRENT}.pyz"), "serve"],
    )
    assert not trial.exists()
    assert (root / "confirmed").read_text() == CURRENT


def test_failed_recovery_is_retryable(state, monkeypatch):
    root, trial = state
    trial.write_text(NEXT)
    restart = Mock(side_effect=subprocess.TimeoutExpired("systemctl", 65))
    monkeypatch.setattr(manager, "systemctl", restart)
    with pytest.raises(subprocess.TimeoutExpired):
        manager.recover()
    assert trial.read_text() == "rollback"
    assert (root / "confirmed").read_text() == CURRENT
    restart.side_effect = None
    manager.recover()
    assert not trial.exists()


@pytest.mark.parametrize("prerelease", [False, True])
def test_updater_skips_non_new_stable_releases(state, monkeypatch, prerelease):
    monkeypatch.setattr(manager, "config", dict)
    monkeypatch.setattr(manager, "probe_command", lambda _: ["probe"])
    monkeypatch.setattr(manager, "download", lambda _: manager.json.dumps({
        "draft": False,
        "prerelease": prerelease,
        "assets": [{"name": manager.ASSET}, {"name": manager.BUNDLE}],
        "tag_name": NEXT if prerelease else CURRENT,
    }).encode())
    stage = Mock()
    monkeypatch.setattr(manager, "stage_release", stage)
    manager.update()
    stage.assert_not_called()


def test_upstream_outage_prevents_a_trial(state, monkeypatch):
    root, trial = state
    monkeypatch.setattr(manager, "config", dict)
    monkeypatch.setattr(manager, "probe_command", lambda _: ["probe"])
    monkeypatch.setattr(manager, "latest_release", lambda: NEXT)
    monkeypatch.setattr(manager, "stage_release", Mock())
    monkeypatch.setattr(manager.subprocess, "run", Mock(side_effect=subprocess.CalledProcessError(1, ["probe"])))
    with pytest.raises(subprocess.CalledProcessError):
        manager.update()
    assert not trial.exists()
    assert not (root / "rejected").exists()


def test_attestation_failure_does_not_stage_package(state, monkeypatch):
    root, _ = state
    monkeypatch.setattr(manager, "download", lambda _: b"untrusted bytes")
    verify = Mock(side_effect=subprocess.CalledProcessError(1, ["gh"]))
    monkeypatch.setattr(manager.subprocess, "run", verify)
    with pytest.raises(subprocess.CalledProcessError):
        manager.stage_release(NEXT)
    argv = verify.call_args.args[0]
    assert argv[:3] == ["gh", "attestation", "verify"]
    assert argv[argv.index("--signer-workflow") + 1] == manager.SIGNER
    assert argv[argv.index("--source-ref") + 1] == f"refs/tags/{NEXT}"
    assert not (root / "releases" / f"{NEXT}.pyz").exists()


def test_installer_enables_the_relay_and_leaves_updates_opt_in(tmp_path, monkeypatch):
    address = "100.85.98.18"
    units = tmp_path / "systemd"
    units.mkdir()
    package = tmp_path / manager.ASSET
    build(package)
    monkeypatch.setattr(manager, "ROOT", tmp_path / "opt")
    monkeypatch.setattr(manager, "CONFIG", tmp_path / "config" / "relay.json")
    monkeypatch.setattr(manager, "UNIT_DIR", units)
    monkeypatch.setattr(manager, "wait_for_tailscale_ipv4", lambda timeout: address)
    socket_factory = Mock()
    socket_factory.return_value = socket_context = Mock()
    socket_context.__enter__ = Mock(return_value=Mock())
    socket_context.__exit__ = Mock(return_value=False)
    monkeypatch.setattr(manager.socket, "socket", socket_factory)
    systemctl = Mock()
    monkeypatch.setattr(manager, "systemctl", systemctl)
    if "-" in VERSION:
        monkeypatch.setattr(manager, "package_tag", lambda _: CURRENT)
    manager.install(package, [address], 8888)
    assert manager.config() == {"stations": [address], "port": 8888}
    assert (manager.ROOT / "releases" / f"{CURRENT}.pyz").read_bytes() == package.read_bytes()
    assert [call.args for call in systemctl.call_args_list] == [
        ("daemon-reload",), ("start", manager.SERVICE), ("enable", manager.SERVICE),
    ]
    systemctl.reset_mock()
    with pytest.raises(ValueError, match="already exists"):
        manager.install(package, ["100.64.0.2"], 9999)
    assert manager.config()["port"] == 8888
    systemctl.assert_not_called()
