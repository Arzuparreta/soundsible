"""The station's stock of YouTube visitors, and what it learns about each."""

import threading
import time

import pytest

from shared.downloader.youtube import innertube, visitors

VID = "dQw4w9WgXcQ"


@pytest.fixture
def pool(monkeypatch):
    monkeypatch.delenv("SOUNDSIBLE_YT_PROXY", raising=False)
    return visitors.VisitorPool()


@pytest.fixture
def issued(monkeypatch):
    """YouTube hands out v1, v2, v3…; `None` in `outages` means a failed fetch."""
    values = []

    def fetch():
        values.append(f"v{len(values) + 1}")
        return values[-1]

    monkeypatch.setattr(visitors, "_fetch", fetch)
    return values


def _wait(predicate, timeout=5):
    deadline = time.monotonic() + timeout
    while not predicate() and time.monotonic() < deadline:
        time.sleep(0.01)
    assert predicate()


def test_one_value_serves_every_song(pool, issued):
    assert [pool.take() for _ in range(3)] == ["v1", "v1", "v1"]
    assert issued == ["v1"]


def test_songs_that_arrive_together_wait_for_one_fetch(pool, monkeypatch):
    release, calls = threading.Event(), []

    def slow():
        calls.append(1)
        release.wait(5)
        return "v1"

    monkeypatch.setattr(visitors, "_fetch", slow)
    got = []
    threads = [threading.Thread(target=lambda: got.append(pool.take())) for _ in range(4)]
    for thread in threads:
        thread.start()
    _wait(lambda: calls)
    release.set()
    for thread in threads:
        thread.join(5)
    assert got == ["v1"] * 4 and calls == [1]


def test_a_verified_value_is_preferred_and_a_refused_one_is_replaced(pool, issued):
    pool.take()
    with pool._lock:
        pool._add("spare", pool._egress)
    pool.confirm("spare")
    assert pool.take() == "spare"
    pool.reject("spare")
    assert pool.take() == "v1"
    pool.reject("v1")
    assert pool.take() == "v2"


def test_a_late_verdict_on_a_replaced_value_changes_nothing(pool, issued):
    pool.take()
    pool.reject("v1")
    current = pool.take()
    pool.reject("v1")
    pool.confirm("v1")
    pool.reject(None)
    assert pool.take() == current
    assert pool.stats()["rejected"] == 1


def test_refill_keeps_only_values_that_serve_whole_songs(pool, issued, monkeypatch):
    limited = {"v1", "v3"}
    probed = []

    def probe(value, video_id):
        probed.append((value, video_id))
        return value not in limited

    monkeypatch.setattr(visitors, "probe", probe)
    pool.take()
    pool.refill(VID)
    _wait(lambda: pool.stats()["ready"] == visitors.TARGET and not pool._refilling)
    assert {visitor.value for visitor in pool._visitors} == {"v2", "v4", "v5"}
    assert all(video_id == VID for _, video_id in probed)
    assert pool.stats()["limited"] == 2

    probed.clear()
    pool.refill(VID)
    assert probed == [] and not pool._refilling, "a full pool asks YouTube nothing"


def test_a_song_too_short_to_tell_ends_the_refill(pool, issued, monkeypatch):
    monkeypatch.setattr(visitors, "probe", lambda value, video_id: None)
    pool.refill(VID)
    _wait(lambda: not pool._refilling)
    assert issued == ["v1"] and pool.stats()["available"] == 1


def test_a_failed_fetch_rests_instead_of_repeating(pool, monkeypatch):
    calls = []
    monkeypatch.setattr(visitors, "_fetch", lambda: calls.append(1))
    assert [pool.take() for _ in range(3)] == [None] * 3
    assert calls == [1]
    assert pool.stats()["resting"] is True


def test_a_station_youtube_keeps_refusing_stops_asking(pool, issued):
    for _ in range(visitors._STORM):
        pool.reject(pool.take())
    assert pool.take() is None
    assert len(issued) == visitors._STORM


def test_values_belong_to_the_address_they_were_issued_to(pool, issued, monkeypatch):
    assert pool.take() == "v1"
    monkeypatch.setenv("SOUNDSIBLE_YT_PROXY", "http://relay.invalid:8888")
    assert pool.take() == "v2"


def test_values_expire(pool, issued, monkeypatch):
    pool.take()
    now = time.monotonic()
    monkeypatch.setattr(visitors.time, "monotonic", lambda: now + visitors.TTL_SEC + 1)
    assert pool.take() == "v2"


# ── The probe ────────────────────────────────────────────────────────────────


class _Cdn:
    def __init__(self, status):
        self.status_code, self.asked = status, None

    def get(self, url, **kwargs):
        self.asked = kwargs["headers"]["Range"]
        return self

    def __enter__(self):
        return self

    def __exit__(self, *args):
        return False


@pytest.mark.parametrize("status,verdict", [(206, True), (403, False), (500, None)])
def test_the_probe_reads_past_the_first_mebibyte(monkeypatch, status, verdict):
    cdn = _Cdn(status)
    monkeypatch.setattr(innertube, "session", lambda: cdn)
    monkeypatch.setattr(innertube, "player", lambda video_id, value: {})
    monkeypatch.setattr(innertube, "pick_audio", lambda answer: {"url": "https://x.invalid", "contentLength": "3000000"})
    assert visitors.probe("v", VID) is verdict
    assert int(cdn.asked.removeprefix("bytes=").split("-")[0]) > 1024 * 1024


def test_a_short_song_proves_nothing(monkeypatch):
    monkeypatch.setattr(innertube, "session", lambda: pytest.fail("nothing to ask the CDN"))
    monkeypatch.setattr(innertube, "player", lambda video_id, value: {})
    monkeypatch.setattr(innertube, "pick_audio", lambda answer: {"url": "https://x.invalid", "contentLength": "900000"})
    assert visitors.probe("v", VID) is None


# ── Where the values come from ───────────────────────────────────────────────


def test_the_value_is_read_from_the_page_youtube_sends_its_service_worker(monkeypatch):
    class _Page:
        text = ')]}\'\n[["x",[null,"CgtWaXNpdG9yVmFsdWVMb25nRW5vdWdo"]]]'

        def raise_for_status(self):
            pass

    asked = {}

    class _Session:
        def get(self, url, **kwargs):
            asked.update(kwargs, url=url)
            return _Page()

    monkeypatch.setenv("SOUNDSIBLE_YT_PROXY", "http://relay.invalid:8888")
    monkeypatch.setattr(innertube, "session", _Session)
    assert visitors._fetch() == "CgtWaXNpdG9yVmFsdWVMb25nRW5vdWdo"
    assert asked["url"] == "https://www.youtube.com/sw.js_data"
    assert asked["proxies"]["https"] == "http://relay.invalid:8888"


def test_a_listener_who_leaves_during_the_fetch_does_not_rest_the_path_for_the_others(pool, monkeypatch):
    def interrupted():
        raise KeyboardInterrupt

    monkeypatch.setattr(visitors, "_fetch", interrupted)
    with pytest.raises(KeyboardInterrupt):
        pool.take()
    monkeypatch.setattr(visitors, "_fetch", lambda: "v1")
    assert pool.take() == "v1"


def test_a_value_fetched_before_the_station_moved_is_not_used_after(pool, monkeypatch):
    """It is only good from the address it was issued to."""
    egress = [""]
    monkeypatch.setattr(visitors, "yt_proxy", lambda: egress[0])

    def moves():
        egress[0] = "http://relay.invalid"
        return "from the old address"

    monkeypatch.setattr(visitors, "_fetch", moves)
    pool.take()
    monkeypatch.setattr(visitors, "_fetch", lambda: "from the relay")
    assert pool.take() == "from the relay"
