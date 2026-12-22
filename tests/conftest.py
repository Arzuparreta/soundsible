"""
Shared test fixtures.

Every request in the running engine executes with a user bound (see the
``before_request`` hook in :mod:`shared.api`), because managers resolve their
paths through that binding. Tests exercise those managers directly, so they get
the same treatment here — plus a throwaway runtime directory, so a test never
writes into the developer's real `~/.config/soundsible`.
"""

import json
import os
from pathlib import Path
import statistics

import pytest
import requests

from shared.app_config import set_output_dir
from shared.runtime import RuntimeConfig, configure_runtime, reset_runtime
from shared.identity.user_context import bind_user, unbind_user

TEST_USER_ID = "testuser"

#: Seconds each test file takes, for `--ci-group`. Only the balance of the
#: groups depends on them: every collected file belongs to exactly one group.
#: CI measures them on every nightly run and hands both groups the same values
#: in SOUNDSIBLE_CI_DURATIONS (scripts/ci.py); this file is the seed used
#: before any measurement exists, and needs no refreshing.
CI_DURATIONS = Path(__file__).with_name("ci_durations.json")


def pytest_addoption(parser):
    parser.addoption(
        "--ci-group", metavar="INDEX/COUNT", default=None,
        help="run one of COUNT groups of test files of equal recorded duration (CI runs them on separate runners)",
    )
    parser.addoption(
        "--ci-durations-out", metavar="PATH", default=None,
        help="write the seconds each test file took (setup + call + teardown) to PATH as JSON",
    )


def ci_durations():
    measured = os.environ.get("SOUNDSIBLE_CI_DURATIONS", "").strip()
    if measured:
        return {name: float(value) for name, value in json.loads(measured).items()}
    return json.loads(CI_DURATIONS.read_text())["seconds"] if CI_DURATIONS.exists() else {}


_file_seconds = {}


def pytest_runtest_logreport(report):
    # Under xdist every worker's reports reach the controller, which writes the file.
    name = report.nodeid.split("::", 1)[0]
    _file_seconds[name] = _file_seconds.get(name, 0.0) + report.duration


def pytest_sessionfinish(session):
    target = session.config.getoption("--ci-durations-out")
    if target and not hasattr(session.config, "workerinput"):
        Path(target).write_text(json.dumps({name: round(seconds, 2) for name, seconds in sorted(_file_seconds.items())}))


def ci_groups(files, count, durations):
    """Map each test file to a group in 1..count, longest file first onto the least loaded group."""
    default = statistics.median(durations.values()) if durations else 1.0
    loads = [0.0] * count
    groups = {}
    for name in sorted(files, key=lambda name: (-durations.get(name, default), name)):
        target = min(range(count), key=lambda index: (loads[index], index))
        loads[target] += durations.get(name, default)
        groups[name] = target + 1
    return groups


def pytest_collection_modifyitems(config, items):
    spec = config.getoption("--ci-group")
    if not spec:
        return
    index, _, count = spec.partition("/")
    index, count = int(index), int(count)
    if not 1 <= index <= count:
        raise pytest.UsageError("--ci-group must be INDEX/COUNT with 1 <= INDEX <= COUNT")
    durations = ci_durations()
    groups = ci_groups({item.nodeid.split("::", 1)[0] for item in items}, count, durations)
    keep = [item for item in items if groups[item.nodeid.split("::", 1)[0]] == index]
    dropped = [item for item in items if groups[item.nodeid.split("::", 1)[0]] != index]
    if dropped:
        config.hook.pytest_deselected(items=dropped)
    items[:] = keep


class _OfflineSession:
    """Stands where a provider's pooled session does. A test that wants an
    answer from there replaces the call it is about."""

    def post(self, *args, **kwargs):
        raise requests.ConnectTimeout("tests do not reach the network")

    get = post


@pytest.fixture(autouse=True)
def offline_providers(monkeypatch):
    """No test asks the real YouTube or MusicBrainz, nor inherits another's
    visitors or MusicBrainz's pause."""
    from shared.downloader.youtube import innertube, visitors
    from shared.providers import musicbrainz

    visitors.pool.reset()
    musicbrainz._search_breaker.answered()
    monkeypatch.setattr(innertube, "session", _OfflineSession)
    monkeypatch.setattr(musicbrainz, "_session", _OfflineSession())


@pytest.fixture(autouse=True)
def isolated_runtime(tmp_path_factory, monkeypatch):
    """Point the runtime at a per-test directory and bind a user to the context."""
    root = tmp_path_factory.mktemp("soundsible")
    runtime = RuntimeConfig(
        host="127.0.0.1",
        port=5005,
        config_dir=(root / "config").resolve(),
        data_dir=(root / "data").resolve(),
        cache_dir=(root / "cache").resolve(),
        log_dir=(root / "logs").resolve(),
        music_dir=(root / "music").resolve(),
        ui_dist=None,
        owner_token_file=None,
        lan_enabled=False,
        advanced_mode=True,
    )
    for name, path in {
        "SOUNDSIBLE_CONFIG_DIR": runtime.config_dir,
        "SOUNDSIBLE_DATA_DIR": runtime.data_dir,
        "SOUNDSIBLE_CACHE_DIR": runtime.cache_dir,
        "SOUNDSIBLE_LOG_DIR": runtime.log_dir,
        "SOUNDSIBLE_MUSIC_DIR": runtime.music_dir,
        "OUTPUT_DIR": runtime.music_dir,
    }.items():
        monkeypatch.setenv(name, str(path))
    # A test that boots the API must not ask GitHub for the newest release.
    monkeypatch.setenv("SOUNDSIBLE_UPDATE_CHECK", "false")
    # A real API boot in a test must not start network recovery against later
    # tests' runtimes. Recovery itself is exercised with an explicit worker.
    from shared import work
    monkeypatch.setattr(work, "start_reaper", lambda: None)
    from shared.media.artwork_recovery import recovery
    monkeypatch.setattr(recovery, "start", lambda: None)
    # Nor look for Classic recordings' audio in the background.
    from shared.classic import audio
    monkeypatch.setattr(audio.checks, "start", lambda *a, **kw: None)
    # The checkout's own pre-move settings file is the developer's, not a test's.
    from shared.downloader import settings as downloader_settings
    monkeypatch.setattr(downloader_settings, "_LEGACY_PATH", root / "no-legacy-settings")
    configure_runtime(runtime)
    for path in (runtime.config_dir, runtime.data_dir, runtime.cache_dir, runtime.log_dir, runtime.music_dir):
        path.mkdir(parents=True, exist_ok=True)
    set_output_dir(runtime.music_dir)

    token = bind_user(TEST_USER_ID)
    try:
        yield runtime
    finally:
        work.reset_runtime()
        # A test that boots the API starts the download pump and the loudness
        # worker, and ending them is `stop_api`'s job, which such tests stub
        # out. Left running they carried on through every later test, writing
        # to whichever runtime was configured: another test's instance.db —
        # a backup test read its SQLite journal mid-write and failed the
        # v0.16.0 tag — and, between tests, the real one under $HOME.
        try:
            from shared.acquisition.orchestrator import orchestrator

            orchestrator.stop_downloader_pump(wait=True)
        except Exception:
            pass
        try:
            from shared.media.loudness import stop_loudness_service_if_started

            stop_loudness_service_if_started()
        except Exception:
            pass
        try:
            from shared.keyfile import reset_key_cache
            from shared.scrobble import stop_scrobble_service_if_started

            # Listening sessions and the delivery thread belong to this test's
            # accounts; the key cache to this test's config directory.
            stop_scrobble_service_if_started()
            reset_key_cache()
        except Exception:
            pass
        unbind_user(token)
        from shared.collection.user_cores import reset_user_cores

        reset_user_cores()
        try:
            from shared.telemetry import reset_telemetry

            reset_telemetry()
        except Exception:
            pass
        try:
            from shared.database import reset_database_managers

            # Managers are cached per database path; the next test gets a new
            # runtime directory, so nothing may survive pointing at this one.
            reset_database_managers()
        except Exception:
            pass
        set_output_dir(None)
        reset_runtime()


@pytest.fixture(scope="session")
def contract_responses():
    """`"<METHOD> <rule>"` -> the definitions a successful answer must match.

    Declared once, in the route catalog's `response` field: a route with a
    schema is validated in every test that calls it.
    """
    from scripts.contract.schema import registry
    from scripts.route_catalog import load

    registry()
    declared = {}
    for key, entry in load()["routes"].items():
        response = entry.get("response")
        if response:
            declared[key] = [response] if isinstance(response, str) else list(response)
    return declared


@pytest.fixture(autouse=True)
def events_contract(monkeypatch):
    """Validate every Socket.IO event the engine emits against the events catalog.

    Emit sites swallow transport errors (an event must not fail the change it
    announces), so a mismatch is collected and fails the test at teardown
    instead of being raised inside them.
    """
    from scripts.contract.schema import ContractError, validate_event
    from shared.presence import realtime

    broken: list[str] = []
    server = realtime.socketio

    def checking(original):
        def emit(event, *args, **kwargs):
            try:
                validate_event(event, args)
            except ContractError as error:
                broken.append(str(error))
            return original(event, *args, **kwargs)
        return emit

    monkeypatch.setattr(server, "emit", checking(server.emit))
    monkeypatch.setattr(server, "call", checking(server.call))
    yield
    if broken:
        raise ContractError("; ".join(broken))


@pytest.fixture(autouse=True)
def contract(monkeypatch, contract_responses):
    """Validate the successful JSON answers of every engine route the catalog gives a schema."""
    from flask import request, request_finished
    from flask.testing import FlaskClient

    from scripts.contract.schema import ContractError, validate_definition

    original = FlaskClient.open

    def checked(self, *args, **kwargs):
        app = self.application
        answers = []

        def capture(sender, response, **extra):
            # Engine routes live in blueprints. A route a test registers on a
            # bare app is a stub standing in for one, not the engine's answer.
            if response.status_code != 200 or not request.url_rule or request.blueprint is None:
                return
            definitions = contract_responses.get(f"{request.method} {request.url_rule.rule}")
            if definitions:
                answers.append((definitions, response))

        with request_finished.connected_to(capture, app):
            response = original(self, *args, **kwargs)
        for definitions, answer in answers:
            if not answer.is_json:
                raise ContractError(f"{definitions[0]}: expected a JSON response")
            if answer.headers.get("Content-Encoding") == "gzip":
                import gzip
                import json

                body = json.loads(gzip.decompress(answer.get_data()))
            else:
                body = answer.get_json(silent=True)
            errors = []
            for definition in definitions:
                try:
                    validate_definition(definition, body)
                    break
                except ContractError as error:
                    errors.append(str(error))
            else:
                raise ContractError("; ".join(errors))
        return response

    monkeypatch.setattr(FlaskClient, "open", checked)
