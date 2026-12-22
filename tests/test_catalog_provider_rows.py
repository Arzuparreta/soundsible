"""Catalog search over kept provider rows: stages, joining, ageing, restarts, budgets."""

import sqlite3
import threading
import time
from types import SimpleNamespace

import pytest

from shared.collection.models import LibraryMetadata, Track
from shared.deezer_catalog import catalog_item
from shared.identity.user_context import current_user_id, user_context
from shared.main.catalog import provider_rows, search as catalog
from shared.providers.musicbrainz import SearchPaused
from tests.test_cooperative_process import isolated_dirs, run_python

PROVIDERS = {
    "deezer": "_deezer_search", "deezer_albums": "_deezer_album_search",
    "musicbrainz": "_musicbrainz_search", "youtube": "_youtube_search",
}


def _row(source, title="Lotus"):
    return catalog_item(item_id=f"{source}:track:{title}", item_type="track", source=source, title=title, artist="Soen")


def _track(track_id, title="Lotus"):
    return Track(id=track_id, title=title, artist="Soen", album="Lotus", duration=300, file_hash=track_id,
                 original_filename=f"{track_id}.mp3", file_size=1, bitrate=320, format="mp3")


class Station:
    """Providers that answer when a test lets them, and a library per account."""

    def __init__(self, monkeypatch):
        self.calls = {name: 0 for name in PROVIDERS}
        self.gates = {name: threading.Event() for name in PROVIDERS}
        self.results = {name: [] for name in PROVIDERS}
        self.libraries = {}
        self.clock = 0.0
        for gate in self.gates.values():
            gate.set()
        for name, attribute in PROVIDERS.items():
            monkeypatch.setattr(catalog, attribute, self._provider(name))
        monkeypatch.setattr(catalog, "engine_api", lambda: {"get_library": self._library})
        real = time.time
        monkeypatch.setattr(provider_rows, "time", SimpleNamespace(time=lambda: real() + self.clock))

    def _provider(self, name):
        def fetch(query, limit):
            self.calls[name] += 1
            assert self.gates[name].wait(5)
            result = self.results[name]
            if isinstance(result, Exception):
                raise result
            return result
        return fetch

    def _library(self):
        tracks = self.libraries.get(current_user_id(), [])
        return SimpleNamespace(metadata=LibraryMetadata(1, tracks, {}, {}), refresh_if_stale=lambda: None)

    def search(self, query="lotus", quick=False):
        return catalog.search(query, {"all"}, 36, quick=quick)

    def restart(self, monkeypatch):
        self.settle()
        provider_rows.store().close()
        monkeypatch.setattr(provider_rows, "_store", None)

    @staticmethod
    def settle():
        """Until no request runs. A request writes its rows to disk just after."""
        store = provider_rows.store()
        deadline = time.monotonic() + 5
        while store._running or any(t.name == "catalog-search" for t in threading.enumerate()):
            assert time.monotonic() < deadline
            time.sleep(0.005)


@pytest.fixture
def station(monkeypatch):
    station = Station(monkeypatch)
    yield station
    for gate in station.gates.values():
        gate.set()
    station.settle()


def _failed(body):
    return {failure["source"]: failure["error"] for failure in body["partial_failures"]}


def _ids(body):
    return {item["id"] for item in body["items"]}


# ── Stages ───────────────────────────────────────────────────────────────────


def test_the_quick_answer_asks_no_provider_and_takes_what_is_already_running(station, monkeypatch):
    monkeypatch.setattr(catalog, "_SEARCH_PROVIDER_HARD_TIMEOUT_SEC", 30)
    monkeypatch.setattr(catalog, "_SEARCH_PROVIDER_BUDGET_SEC", 30)
    station.libraries["testuser"] = [_track("t1")]
    station.results["deezer"] = [_row("deezer", "Lotus Eater")]
    station.gates["deezer"].clear()
    station.gates["youtube"].clear()

    started = time.monotonic()
    quick, cached = station.search(quick=True)
    assert time.monotonic() - started < 10
    assert "library:track:t1" in _ids(quick)
    assert not cached
    assert _failed(quick)["deezer"] == _failed(quick)["youtube"] == "pending"
    assert not any(station.calls.values()), "a request for every letter typed is what Deezer refuses"

    threading.Timer(0.1, lambda: [gate.set() for gate in station.gates.values()]).start()
    complete, _ = station.search()
    assert {"library:track:t1", "deezer:track:Lotus Eater"} <= _ids(complete)
    assert complete["partial_failures"] == []
    assert station.calls == {name: 1 for name in PROVIDERS}


def test_a_quick_answer_over_kept_rows_is_the_complete_one(station):
    station.results["deezer"] = [_row("deezer"), _row("deezer", "Lotus Eater")]
    station.results["youtube"] = [_row("youtube")]
    station.search()
    station.settle()  # On a busy machine a provider can miss the first answer.
    complete, _ = station.search()
    quick, cached = station.search("  LOTUS ", quick=True)

    assert cached
    for field in ("top_result", "items", "sections", "partial_failures"):
        assert quick[field] == complete[field]
    assert station.calls["deezer"] == 1


def test_simultaneous_searches_share_one_request_across_accounts(station):
    station.results["deezer"] = [_row("deezer")]
    station.gates["deezer"].clear()
    bodies = []

    def ask(user):
        with user_context(user):
            bodies.append(station.search()[0])

    threads = [threading.Thread(target=ask, args=(user,)) for user in ("ana", "berto", "carla")]
    for thread in threads:
        thread.start()
    time.sleep(0.1)
    station.gates["deezer"].set()
    for thread in threads:
        thread.join(5)
    assert len(bodies) == 3 and all("deezer:track:Lotus" in _ids(body) for body in bodies)
    assert station.calls["deezer"] == 1


def test_routes_pass_the_stage_and_ignore_unknown_ones(monkeypatch):
    from flask import Flask
    from shared.main.pages import search as page
    from shared.main.routes.catalog import catalog_bp

    seen = []

    def search(query, types, limit, *, quick=False):
        seen.append(quick)
        return {"query": query, "items": [], "sections": [],
                "partial_failures": [{"source": "deezer", "error": "pending"}] if quick else []}, False

    monkeypatch.setattr(catalog, "search", search)
    app = Flask(__name__)
    app.register_blueprint(catalog_bp)
    client = app.test_client()
    for stage in ("&stage=quick", "", "&stage=later"):
        assert client.get(f"/api/catalog/search?q=lotus{stage}").status_code == 200
    partial = [page.build({"q": "lotus", **extra})["partial"] for extra in ({"stage": "quick"}, {}, {"stage": "later"})]
    assert seen == [True, False, False] * 2
    assert partial == [True, False, False]


# ── Accounts ─────────────────────────────────────────────────────────────────


def test_a_saved_song_is_owned_at_once_and_only_by_its_account(station):
    station.results["deezer"] = [{**_row("deezer"), "duration": 300}]
    with user_context("ana"):
        before, _ = station.search()
        station.libraries["ana"] = [_track("t1")]
        after, cached = station.search()
    with user_context("berto"):
        other, _ = station.search()

    assert not any(item["action_state"]["in_library"] for item in before["items"])
    assert any(item["track_id"] == "t1" for item in after["items"]) and cached
    assert not any(item["action_state"]["in_library"] or item["track_id"] for item in other["items"])
    assert station.calls["deezer"] == 1


def test_the_file_holds_neither_queries_nor_accounts(station):
    station.libraries["testuser"] = [_track("private-track", "Lotus secreto")]
    station.results["deezer"] = [_row("deezer", "Otra")]
    station.search("lotus secreto")
    station.settle()

    db = sqlite3.connect(provider_rows.store().path)
    stored = db.execute("SELECT key FROM provider_rows").fetchall()
    db.close()
    assert len(stored) == 1 and len(stored[0][0]) == 64
    contents = b"".join(path.read_bytes() for path in provider_rows.store().path.parent.glob("catalog-search*"))
    assert b"secreto" not in contents and b"testuser" not in contents
    assert "library" not in {entry for memory in provider_rows.store()._memory.values() for entry in memory.text.split('"')}


# ── Ageing ───────────────────────────────────────────────────────────────────


def test_stale_rows_are_served_at_once_while_one_request_replaces_them(station):
    station.results["deezer"] = [_row("deezer", "Lotus old")]
    station.search()
    station.settle()
    station.clock = provider_rows.LIFETIMES["deezer"].fresh + 60
    station.results["deezer"] = [_row("deezer", "Lotus new")]
    station.gates["deezer"].clear()

    for _ in range(3):
        body, cached = station.search()
        assert "deezer:track:Lotus old" in _ids(body)
        assert "deezer" not in _failed(body)
    station.gates["deezer"].set()
    station.settle()
    assert station.calls["deezer"] == 2
    assert "deezer:track:Lotus new" in _ids(station.search()[0])


@pytest.mark.parametrize("outcome", [[], RuntimeError("down")])
def test_a_refresh_that_brings_nothing_keeps_the_rows(station, outcome):
    station.results["deezer"] = [_row("deezer")]
    station.search()
    station.settle()
    station.clock = provider_rows.LIFETIMES["deezer"].fresh + 60
    station.results["deezer"] = outcome
    station.search()
    station.settle()

    body, _ = station.search()
    assert "deezer:track:Lotus" in _ids(body)
    assert station.calls["deezer"] == 2, "and the provider is not asked again on every search"


def test_rows_past_their_usable_life_are_asked_for_again(station, monkeypatch):
    station.results["deezer"] = [_row("deezer", "Lotus old")]
    station.search()
    station.restart(monkeypatch)
    station.clock = provider_rows.LIFETIMES["deezer"].usable + 60
    station.results["deezer"] = [_row("deezer", "Lotus new")]

    assert _ids(station.search()[0]) == {"deezer:track:Lotus new"}


def test_empty_and_failed_answers_are_remembered_only_briefly(station):
    station.results["deezer"] = RuntimeError("down")
    for _ in range(2):
        body, _ = station.search()
        assert _failed(body) == {"deezer": "down"}
    assert station.calls["deezer"] == station.calls["youtube"] == 1

    station.clock = provider_rows.FAILURE_SEC + 1
    station.results["deezer"] = [_row("deezer")]
    assert "deezer:track:Lotus" in _ids(station.search()[0])
    assert station.calls["youtube"] == 1

    station.clock = provider_rows.EMPTY_SEC + 1
    station.search()
    assert station.calls["youtube"] == 2 and station.calls["deezer"] == 2


def test_an_album_answer_without_its_evidence_is_asked_for_again(station):
    station.results["deezer_albums"] = provider_rows.ProvisionalRows([_row("deezer")])
    station.search()
    station.results["deezer_albums"] = [_row("deezer")]
    body, cached = station.search()
    station.settle()
    assert cached and "deezer:track:Lotus" in _ids(body)
    assert station.calls["deezer_albums"] == 1, "a provider that is refusing is not asked with every search"
    station.clock += provider_rows.FAILURE_SEC + 1
    station.search()
    station.settle()
    station.search()
    assert station.calls["deezer_albums"] == 2


# ── The file ─────────────────────────────────────────────────────────────────


def test_rows_survive_a_restart(station, monkeypatch):
    station.results["deezer"] = [_row("deezer", "Señal ñandú")]
    before, _ = station.search("señal")
    station.restart(monkeypatch)
    after, _ = station.search("señal", quick=True)

    assert after["items"] == before["items"]
    assert station.calls["deezer"] == 1


@pytest.mark.parametrize("damage", ["not a database at all" * 500, ""])
def test_a_damaged_file_is_rebuilt(station, monkeypatch, damage):
    station.results["deezer"] = [_row("deezer")]
    station.search()
    station.restart(monkeypatch)
    path = provider_rows.store().path
    for suffix in ("-wal", "-shm"):
        path.with_name(path.name + suffix).unlink(missing_ok=True)
    path.write_text(damage)

    assert "deezer:track:Lotus" in _ids(station.search()[0])
    station.restart(monkeypatch)
    assert "deezer:track:Lotus" in _ids(station.search(quick=True)[0])
    assert station.calls["deezer"] == 2


def test_a_damaged_row_is_asked_for_again(station, monkeypatch):
    station.results["deezer"] = [_row("deezer")]
    station.search()
    station.restart(monkeypatch)
    db = sqlite3.connect(provider_rows.store().path)
    with db:
        db.execute("UPDATE provider_rows SET body = ?", (b"\x78\x01garbage",))
    db.close()

    assert "deezer:track:Lotus" in _ids(station.search()[0])
    assert station.calls["deezer"] == 2


def test_the_file_and_the_memory_stay_bounded(station, monkeypatch):
    monkeypatch.setattr(provider_rows, "_DISK_ROWS", 3)
    monkeypatch.setattr(provider_rows, "_TRIM_EVERY", 1)
    monkeypatch.setattr(provider_rows, "_MEMORY_ENTRIES", 2)
    station.results["deezer"] = [_row("deezer")]
    for index in range(6):
        station.search(f"lotus {index}")
        station.settle()

    store = provider_rows.store()
    assert len(store._memory) == 2
    assert store._chars == sum(len(entry.text) for entry in store._memory.values())
    db = sqlite3.connect(store.path)
    newest = {row[0] for row in db.execute("SELECT key FROM provider_rows")}
    db.close()
    assert newest == {provider_rows.request_key("deezer", f"lotus {index}", 25) for index in (3, 4, 5)}


def test_a_folder_that_cannot_be_written_only_costs_the_cache(station, monkeypatch, tmp_path):
    (tmp_path / "file").write_text("")
    monkeypatch.setattr(provider_rows, "get_cache_dir", lambda: tmp_path / "file" / "cache")
    station.results["deezer"] = [_row("deezer")]
    assert "deezer:track:Lotus" in _ids(station.search()[0])
    assert "deezer:track:Lotus" in _ids(station.search()[0])
    assert station.calls["deezer"] == 1


def test_the_engine_process_keeps_rows_without_touching_the_disk_on_the_loop(tmp_path):
    """Under gevent, where a lock or a write in the wrong thread would hang or stall the loop."""
    result = run_python('''
        from shared.cooperative import flush_writes, patch_process
        patch_process()
        import sqlite3, threading, time
        import gevent
        from types import SimpleNamespace
        from shared.main.catalog import provider_rows, search as catalog
        loop = threading.get_native_id()
        for name in ("read", "write"):
            real = getattr(provider_rows._Disk, name)
            def off(self, *args, real=real):
                from gevent import monkey
                assert monkey.get_original("threading", "get_native_id")() != loop, "disk on the loop"
                return real(self, *args)
            setattr(provider_rows._Disk, name, off)
        catalog.local_catalog = lambda query, limit: []
        calls = []
        def deezer(query, limit):
            calls.append(query)
            gevent.sleep(0.05)
            return [catalog.catalog_item(item_id="deezer:track:1", item_type="track", source="deezer", title="Lotus")]
        catalog._deezer_search = deezer
        catalog._deezer_album_search = catalog._musicbrainz_search = catalog._youtube_search = lambda query, limit: []
        quick = gevent.spawn(catalog.search, "lotus", {"all"}, 36, quick=True)
        full = gevent.spawn(catalog.search, "lotus", {"all"}, 36)
        gevent.joinall([quick, full], timeout=30, raise_error=True)
        assert not quick.value[0]["items"] and full.value[0]["items"] and calls == ["lotus"]
        assert flush_writes(30)
        provider_rows.store().close()
        provider_rows._store = None
        body, cached = catalog.search("lotus", {"all"}, 36, quick=True)
        assert body["items"] == full.value[0]["items"], body
        assert calls == ["lotus"]
        # A damaged file is replaced from the writing thread.
        provider_rows.store().close()
        path = provider_rows.store().path
        provider_rows._store = None
        for name in ("-wal", "-shm"):
            path.with_name(path.name + name).unlink(missing_ok=True)
        path.write_bytes(b"x" * 8192)
        assert catalog.search("lotus", {"all"}, 36)[0]["items"]
        assert flush_writes(30)
        assert sqlite3.connect(path).execute("SELECT COUNT(*) FROM provider_rows").fetchone() == (1,)
    ''', env=isolated_dirs(tmp_path))
    assert result.returncode == 0, result.stderr[-3000:]


# ── Budgets ──────────────────────────────────────────────────────────────────


def test_musicbrainz_never_holds_an_answer_and_still_fills_the_cache(station, monkeypatch):
    # Long enough that waiting for them would show on the slowest machine.
    monkeypatch.setattr(catalog, "_SEARCH_PROVIDER_BUDGET_SEC", 30)
    station.results["deezer"] = [_row("deezer")]
    station.results["musicbrainz"] = [_row("musicbrainz", "Lotus rare")]
    station.gates["musicbrainz"].clear()

    started = time.monotonic()
    first, _ = station.search()
    assert time.monotonic() - started < 10
    assert _failed(first) == {"musicbrainz": "timed out"}

    # With everything else at hand there is nothing to wait beside.
    monkeypatch.setattr(catalog, "_CORROBORATION_GRACE_SEC", 30)
    started = time.monotonic()
    station.search()
    assert time.monotonic() - started < 10

    station.gates["musicbrainz"].set()
    station.settle()
    later, _ = station.search()
    assert "musicbrainz:track:Lotus rare" in _ids(later)
    assert later["partial_failures"] == [] and station.calls["musicbrainz"] == 1


def test_an_abandoned_provider_is_there_for_the_next_search(station, monkeypatch):
    monkeypatch.setattr(catalog, "_SEARCH_PROVIDER_BUDGET_SEC", 0.05)
    station.results["deezer"] = [_row("deezer")]
    station.results["youtube"] = [_row("youtube", "Lotus live")]
    station.gates["youtube"].clear()
    assert _failed(station.search()[0]) == {"youtube": "timed out"}
    station.gates["youtube"].set()
    station.settle()
    assert "youtube:track:Lotus live" in _ids(station.search()[0])
    assert station.calls["youtube"] == 1


def test_a_paused_musicbrainz_is_reported_and_costs_nothing(station):
    station.results["deezer"] = [_row("deezer")]
    station.results["musicbrainz"] = SearchPaused("MusicBrainz is not answering")
    body, _ = station.search()
    assert _failed(body) == {"musicbrainz": "MusicBrainz is not answering"}


def test_requests_waiting_on_one_provider_are_bounded(station):
    station.gates["musicbrainz"].clear()
    for index in range(4):
        body, _ = station.search(f"lotus {index}")
    assert "too many" in _failed(body)["musicbrainz"]
    station.gates["musicbrainz"].set()
    station.settle()
    assert station.calls["musicbrainz"] == 2


def test_a_library_that_fails_leaves_the_providers(station, monkeypatch):
    station.results["deezer"] = [_row("deezer")]
    monkeypatch.setattr(catalog, "local_catalog", lambda query, limit: (_ for _ in ()).throw(OSError("share gone")))
    body, _ = station.search()
    assert _ids(body) == {"deezer:track:Lotus"}
    assert _failed(body) == {"library": "share gone"}


def test_accents_are_part_of_the_question_and_case_is_not():
    key = provider_rows.request_key
    assert key("youtube", "Rosalía  MALAMENTE") == key("youtube", "rosalía malamente")
    assert key("youtube", "si") != key("youtube", "sí")
    assert key("youtube", "si", 25) != key("youtube", "si", 10)
    assert key("youtube", "\ud800ra")
