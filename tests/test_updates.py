"""Checking for a newer release, and installing it from a git checkout.

The checkout is a real git repository with an `origin`, so fetching the tag,
the ancestry check, the move and the rollback run the same git commands they
run on a station.
"""

from __future__ import annotations

import json
import os
import subprocess
from types import SimpleNamespace

import pytest

from shared import updates
from shared.identity.hardening import _reset_rate_limits_for_tests
from shared.identity.users import ROLE_ADMIN, create_user


def _git(cwd, *args):
    return subprocess.run(["git", "-C", str(cwd), *args], check=True, capture_output=True, text=True).stdout.strip()


def _commit(cwd, name, text, tag=None):
    (cwd / name).parent.mkdir(parents=True, exist_ok=True)
    (cwd / name).write_text(text)
    _git(cwd, "add", name)
    _git(cwd, "commit", "--quiet", "-m", name)
    if tag:
        _git(cwd, "tag", tag)
    return _git(cwd, "rev-parse", "HEAD")


@pytest.fixture
def checkout(tmp_path, monkeypatch):
    """A station checkout at v0.1.0 whose origin has v0.2.0 as well."""
    upstream = tmp_path / "upstream"
    upstream.mkdir()
    _git(upstream, "init", "--quiet", "-b", "main")
    _git(upstream, "config", "user.email", "test@example.invalid")
    _git(upstream, "config", "user.name", "Test")
    _commit(upstream, "ui_web/package-lock.json", "{}", tag="v0.1.0")
    station = tmp_path / "station"
    subprocess.run(["git", "clone", "--quiet", str(upstream), str(station)], check=True)
    _git(station, "config", "user.email", "test@example.invalid")
    _git(station, "config", "user.name", "Test")
    release = _commit(upstream, "shared/new.py", "new", tag="v0.2.0")

    monkeypatch.setattr(updates, "ROOT", station)
    monkeypatch.setattr(updates, "resolve_version", lambda: "0.1.0")
    monkeypatch.setattr(updates, "_latest", {"tag": "v0.2.0", "version": "0.2.0", "url": "https://example.invalid/v0.2.0"})
    monkeypatch.setattr(updates, "_next_check", float("inf"))
    monkeypatch.setattr(updates, "_restart_supported", True)
    monkeypatch.setattr(updates, "_restart_requested", False)
    monkeypatch.setattr(updates.shutil, "which", lambda name: f"/usr/bin/{name}")
    installs = []
    monkeypatch.setattr(updates, "_install_web_dependencies", lambda: installs.append("npm ci"))
    restarts = []
    monkeypatch.setattr(updates, "_reexec", lambda: restarts.append(True))
    return SimpleNamespace(path=station, upstream=upstream, release=release, installs=installs, restarts=restarts)


def _journal(checkout):
    return json.loads(_journal_path(checkout).read_text())


def _journal_path(checkout):
    return checkout.path / ".git" / updates.JOURNAL_NAME


def test_versions_are_compared_as_releases():
    assert updates.parse_version("v0.43.0") == (0, 43, 0)
    assert updates.parse_version("0.43.10") > updates.parse_version("0.43.9")
    # A release candidate and a build of main are not releases.
    assert updates.parse_version("0.44.0-rc.1") is None
    assert updates.parse_version("edge") is None


def test_a_clean_checkout_can_install_the_newer_release(checkout):
    status = updates.status()
    assert status["available"] is True
    assert status["can_apply"] is True
    assert (status["current"], status["latest"], status["reason"]) == ("0.1.0", "0.2.0", None)


def test_the_notice_shows_without_a_way_to_install(checkout, monkeypatch):
    # Not started by `run.py --daemon`: a container, the desktop app.
    monkeypatch.setattr(updates, "_restart_supported", False)
    status = updates.status()
    assert (status["available"], status["can_apply"], status["reason"]) == (True, False, "unsupported")


def test_local_changes_keep_the_update_manual(checkout):
    (checkout.path / "ui_web/package-lock.json").write_text('{"edited": true}')
    status = updates.status()
    assert (status["can_apply"], status["reason"]) == (False, "modified")


def test_nothing_is_offered_to_a_build_that_is_not_a_release(checkout, monkeypatch):
    monkeypatch.setattr(updates, "resolve_version", lambda: "edge")
    assert updates.status()["available"] is False
    monkeypatch.setattr(updates, "resolve_version", lambda: "0.2.0")
    assert updates.status()["available"] is False


def test_a_build_of_main_is_told_about_a_release_it_lacks(checkout, monkeypatch):
    monkeypatch.setattr(updates, "resolve_version", lambda: "0.0.0-edge+c66d0d9")
    monkeypatch.setattr(updates, "_latest", {**updates._latest, "edge_behind": True})
    status = updates.status()
    assert (status["available"], status["latest"]) == (True, "0.2.0")
    monkeypatch.setattr(updates, "_latest", {**updates._latest, "edge_behind": False})
    assert updates.status()["available"] is False


@pytest.mark.parametrize(("compare", "behind"), [
    ("behind", True), ("diverged", True), ("ahead", False), ("identical", False),
])
def test_a_build_of_main_asks_github_how_it_compares_with_the_release(monkeypatch, compare, behind):
    monkeypatch.setattr(updates, "resolve_version", lambda: "0.0.0-edge+c66d0d9")
    asked = []

    def github(url):
        asked.append(url)
        if url == updates.RELEASES_URL:
            return {"tag_name": "v0.44.0", "html_url": "https://example.invalid/v0.44.0"}
        return {"status": compare}

    monkeypatch.setattr(updates, "_github", github)
    assert updates._fetch_latest()["edge_behind"] is behind
    assert asked[1] == f"{updates.REPOSITORY_API}/compare/v0.44.0...c66d0d9"


def test_a_release_build_does_not_ask_for_a_comparison(monkeypatch):
    monkeypatch.setattr(updates, "resolve_version", lambda: "0.43.0")
    asked = []
    monkeypatch.setattr(updates, "_github", lambda url: asked.append(url) or {"tag_name": "v0.44.0"})
    assert "edge_behind" not in updates._fetch_latest()
    assert asked == [updates.RELEASES_URL]


def test_the_manual_steps_match_the_installation(checkout, monkeypatch):
    monkeypatch.setattr(updates, "_in_container", lambda: True)
    assert updates.status()["guide"] == updates.DOCKER_GUIDE
    monkeypatch.setattr(updates, "_in_container", lambda: False)
    assert updates.status()["guide"] == updates.INSTALL_GUIDE


def test_the_check_can_be_turned_off(monkeypatch):
    monkeypatch.setattr(updates, "_next_check", 0.0)
    monkeypatch.setattr(updates, "_checking", False)
    monkeypatch.setenv("SOUNDSIBLE_UPDATE_CHECK", "false")
    asked = []
    monkeypatch.setattr(updates, "_fetch_latest", lambda: asked.append(True))
    updates.status()
    assert asked == []


def test_check_for_updates_asks_github_at_once(monkeypatch):
    monkeypatch.setenv("SOUNDSIBLE_UPDATE_CHECK", "on")
    monkeypatch.setattr(updates, "resolve_version", lambda: "0.43.0")
    monkeypatch.setattr(updates, "_latest", None)
    monkeypatch.setattr(updates, "_next_check", float("inf"))
    monkeypatch.setattr(updates, "_checked_at", 0.0)
    monkeypatch.setattr(updates, "_checking", False)
    monkeypatch.setattr(updates, "_check_failed", False)
    monkeypatch.setattr(updates, "_github", lambda url: {"tag_name": "v0.44.0", "html_url": None})
    # Run the check in this thread, so its answer is there when the test reads it.
    monkeypatch.setattr(updates, "threading", SimpleNamespace(Thread=lambda target, **_: SimpleNamespace(start=target)))

    # The scheduled check is hours away; opening About keeps the old answer.
    assert updates.status()["latest"] is None
    answer = updates.check_now()
    assert (answer["latest"], answer["available"], answer["check_failed"]) == ("0.44.0", True, False)
    assert updates._next_check > updates._checked_at + updates.CHECK_INTERVAL_SEC - 5


def test_check_for_updates_pressed_again_reuses_the_last_answer(monkeypatch):
    monkeypatch.setattr(updates, "_next_check", float("inf"))
    monkeypatch.setattr(updates, "_checked_at", updates.time.time())
    asked = []
    monkeypatch.setattr(updates, "_fetch_latest", lambda: asked.append(True))
    updates.check_now()
    assert asked == []
    assert updates._next_check == float("inf")


def test_a_failed_check_is_reported_and_retried_sooner(monkeypatch):
    monkeypatch.setenv("SOUNDSIBLE_UPDATE_CHECK", "on")
    monkeypatch.setattr(updates, "_checked_at", 0.0)
    monkeypatch.setattr(updates, "_check_failed", False)

    def offline(url):
        raise OSError("no network")

    monkeypatch.setattr(updates, "_github", offline)
    monkeypatch.setattr(updates, "threading", SimpleNamespace(Thread=lambda target, **_: SimpleNamespace(start=target)))
    assert updates.check_now()["check_failed"] is True
    assert updates._next_check <= updates.time.time() + updates.RETRY_INTERVAL_SEC


def test_the_player_hides_the_check_when_it_is_turned_off(monkeypatch):
    monkeypatch.setenv("SOUNDSIBLE_UPDATE_CHECK", "off")
    assert updates.status()["enabled"] is False


def test_an_update_fetches_the_tag_moves_on_restart_and_completes(checkout, monkeypatch):
    previous = _git(checkout.path, "rev-parse", "HEAD")
    assert updates.request_update() == "0.2.0"
    assert updates._restart_requested is True
    assert _journal(checkout) == {"state": "pending", "target": "v0.2.0", "previous": previous}
    # The running engine changed nothing in the checkout.
    assert _git(checkout.path, "rev-parse", "HEAD") == previous

    updates.apply_pending()
    assert _git(checkout.path, "rev-parse", "HEAD") == checkout.release
    # The modules this process imported came from the old commit: start afresh.
    assert checkout.restarts == [True]
    assert (checkout.path / "shared/new.py").is_file()
    assert _journal(checkout)["state"] == "starting"
    assert _journal(checkout)["pid"] == os.getpid()
    # Same lockfile in both releases: node_modules is left alone.
    assert checkout.installs == []

    updates.confirm_started()
    assert not _journal_path(checkout).exists()


def test_a_changed_lockfile_reinstalls_the_web_dependencies(checkout):
    _commit(checkout.upstream, "ui_web/package-lock.json", '{"lockfileVersion": 3}', tag="v0.2.1")
    updates._latest = {"tag": "v0.2.1", "version": "0.2.1", "url": None}
    updates.request_update()
    updates.apply_pending()
    assert checkout.installs == ["npm ci"]


def test_an_engine_that_died_while_starting_is_rolled_back(checkout, monkeypatch):
    previous = _git(checkout.path, "rev-parse", "HEAD")
    updates.request_update()
    updates.apply_pending()
    # The next start is another process: the first never reached the server.
    journal = _journal(checkout)
    journal["pid"] = os.getpid() + 1
    _journal_path(checkout).write_text(json.dumps(journal))

    updates.apply_pending()
    assert _git(checkout.path, "rev-parse", "HEAD") == previous
    assert not (checkout.path / "shared/new.py").exists()
    assert _journal(checkout)["state"] == "failed"
    error = updates.status()["error"]
    assert error["version"] == "0.2.0"
    assert error["message"]


def test_a_checkout_moved_by_hand_is_not_rolled_back(checkout):
    updates.request_update()
    updates.apply_pending()
    journal = _journal(checkout)
    journal["pid"] = os.getpid() + 1
    _journal_path(checkout).write_text(json.dumps(journal))
    _git(checkout.path, "reset", "--quiet", "--keep", "v0.1.0")

    updates.apply_pending()
    assert not _journal_path(checkout).exists()


def test_a_failed_move_restores_the_previous_commit(checkout, monkeypatch):
    previous = _git(checkout.path, "rev-parse", "HEAD")
    _commit(checkout.upstream, "ui_web/package-lock.json", '{"lockfileVersion": 3}', tag="v0.2.1")
    updates._latest = {"tag": "v0.2.1", "version": "0.2.1", "url": None}
    updates.request_update()

    def offline():
        raise RuntimeError("npm ci failed with status 1")

    monkeypatch.setattr(updates, "_install_web_dependencies", offline)
    updates.apply_pending()
    assert _git(checkout.path, "rev-parse", "HEAD") == previous
    assert _journal(checkout)["state"] == "failed"
    assert "npm ci" in _journal(checkout)["message"]


def test_local_commits_the_release_lacks_refuse_the_update(checkout):
    _commit(checkout.path, "local.txt", "mine")
    with pytest.raises(updates.UpdateRefused) as refused:
        updates.request_update()
    assert refused.value.code == "diverged"
    assert not _journal_path(checkout).exists()


@pytest.fixture
def client():
    from shared.api import app

    _reset_rate_limits_for_tests()
    app.config["TESTING"] = True
    with app.test_client() as test_client:
        yield test_client


def test_any_client_reads_the_status_but_only_an_admin_installs(checkout, client, monkeypatch):
    stops = []
    monkeypatch.setattr("shared.api.stop_server_soon", lambda: stops.append(True))
    body = client.get("/api/updates").get_json()
    assert (body["latest"], body["can_apply"]) == ("0.2.0", True)
    assert client.post("/api/updates/apply").status_code in (401, 403)
    assert stops == []

    create_user("owner", password="secret123", role=ROLE_ADMIN)
    assert client.post("/api/auth/login", json={"username": "owner", "password": "secret123"}).status_code == 200
    response = client.post("/api/updates/apply")
    assert response.status_code == 202
    assert response.get_json() == {"status": "restarting", "version": "0.2.0"}
    assert stops == [True]


def test_any_client_may_ask_for_a_check(checkout, client, monkeypatch):
    monkeypatch.setattr(updates, "_checked_at", updates.time.time())
    response = client.post("/api/updates/check")
    assert response.status_code == 200
    assert response.get_json()["latest"] == "0.2.0"


def test_a_refused_update_says_why(checkout, client, monkeypatch):
    monkeypatch.setattr(updates, "_restart_supported", False)
    create_user("owner", password="secret123", role=ROLE_ADMIN)
    client.post("/api/auth/login", json={"username": "owner", "password": "secret123"})
    response = client.post("/api/updates/apply")
    assert response.status_code == 409
    assert response.get_json()["code"] == "unsupported"


def test_new_requirements_wait_for_a_virtualenv_nobody_else_holds(checkout, monkeypatch):
    _commit(checkout.upstream, "requirements.txt", "flask\n", tag="v0.2.1")
    updates._latest = {"tag": "v0.2.1", "version": "0.2.1", "url": None}
    # The menu that started this engine keeps a reader on the same virtualenv.
    monkeypatch.setattr(updates, "_environment_is_exclusive", lambda: False)
    with pytest.raises(updates.UpdateRefused) as refused:
        updates.request_update()
    assert refused.value.code == "shared_environment"
    assert not _journal_path(checkout).exists()

    monkeypatch.setattr(updates, "_environment_is_exclusive", lambda: True)
    assert updates.request_update() == "0.2.1"


def test_the_environment_is_exclusive_only_when_its_writer_lease_is_free(monkeypatch):
    from shared import runtime_updates

    class Lease:
        def __init__(self, free):
            self.free, self.reads = free, 0

        def try_write(self):
            return self.free

        def read(self):
            self.reads += 1

    monkeypatch.setattr(runtime_updates, "_launcher_lease", None)
    assert runtime_updates.environment_is_exclusive() is False
    held = Lease(free=False)
    monkeypatch.setattr(runtime_updates, "_launcher_lease", held)
    assert runtime_updates.environment_is_exclusive() is False
    free = Lease(free=True)
    monkeypatch.setattr(runtime_updates, "_launcher_lease", free)
    assert runtime_updates.environment_is_exclusive() is True
    # The engine goes back to reading: it keeps running on this environment.
    assert free.reads == 1


def test_a_start_that_raises_is_logged_rolled_back_and_restarted(checkout, capsys):
    previous = _git(checkout.path, "rev-parse", "HEAD")
    updates.request_update()
    updates.apply_pending()
    checkout.restarts.clear()
    try:
        raise RuntimeError("broken release")
    except RuntimeError:
        updates.recover_failed_start()
    assert "RuntimeError: broken release" in capsys.readouterr().err
    assert _git(checkout.path, "rev-parse", "HEAD") == previous
    assert _journal(checkout)["state"] == "failed"
    assert checkout.restarts == [True]
