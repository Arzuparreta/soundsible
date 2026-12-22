"""The MusicBrainz client: one pooled session, and a search that stops when nobody answers."""

from types import SimpleNamespace

import pytest
import requests

from shared.providers import musicbrainz


class Service:
    """MusicBrainz behind the shared session, answering or failing as told."""

    def __init__(self):
        self.calls = []
        self.status = 200
        self.down = False

    def get(self, url, **kwargs):
        self.calls.append(url)
        if self.down:
            raise requests.ConnectTimeout("no answer")
        response = requests.Response()
        response.status_code = self.status
        response._content = b'{"recordings": [{"id": "r1"}], "works": [{"id": "w1"}]}'
        response.url = url
        return response


@pytest.fixture
def service(monkeypatch):
    fake = Service()
    clock = SimpleNamespace(now=1000.0)
    monkeypatch.setattr(musicbrainz, "session", lambda: fake)
    monkeypatch.setattr(musicbrainz, "monotonic", lambda: clock.now)
    monkeypatch.setattr(musicbrainz, "sleep", lambda seconds: setattr(clock, "now", clock.now + seconds))
    monkeypatch.setattr(musicbrainz, "_next_request", 0.0)
    monkeypatch.setattr(musicbrainz, "_search_breaker", musicbrainz._Breaker(3, 300.0))
    musicbrainz.clear_cache()
    fake.clock = clock
    yield fake
    musicbrainz.clear_cache()


def test_searches_pause_after_failures_in_a_row_and_resume_with_one_probe(service):
    service.down = True
    for index in range(3):
        with pytest.raises(requests.RequestException):
            musicbrainz.search_recordings(f"song {index}", 25)
    with pytest.raises(musicbrainz.SearchPaused):
        musicbrainz.search_recordings("song 4", 25)
    assert len(service.calls) == 3, "a paused search never reaches MusicBrainz"

    # The probe after the pause fails: one request, and the pause starts again.
    service.clock.now += 301
    with pytest.raises(requests.RequestException):
        musicbrainz.search_recordings("song 5", 25)
    with pytest.raises(musicbrainz.SearchPaused):
        musicbrainz.search_recordings("song 6", 25)
    assert len(service.calls) == 4

    service.down = False
    service.clock.now += 301
    assert musicbrainz.search_recordings("song 7", 25) == [{"id": "r1"}]
    assert musicbrainz.search_recordings("song 8", 25) == [{"id": "r1"}]


def test_a_paused_search_does_not_silence_discovery_or_classic(service):
    service.down = True
    for index in range(3):
        with pytest.raises(requests.RequestException):
            musicbrainz.search_recordings(f"song {index}", 25)
    service.down = False

    assert musicbrainz.search_works("requiem") == [{"id": "w1"}]


@pytest.mark.parametrize("status, paused", [(503, True), (429, True), (400, False)])
def test_only_a_refusal_of_the_service_counts(service, status, paused):
    """A query MusicBrainz cannot parse is an answer, not an outage."""
    service.status = status
    for index in range(3):
        with pytest.raises(requests.HTTPError):
            musicbrainz.search_recordings(f"song {index}", 25)
    service.status = 200
    if paused:
        with pytest.raises(musicbrainz.SearchPaused):
            musicbrainz.search_recordings("next", 25)
    else:
        assert musicbrainz.search_recordings("next", 25)


def test_requests_stay_one_second_apart(service):
    started = service.clock.now
    musicbrainz.search_recordings("one", 25)
    musicbrainz.search_works("two")
    musicbrainz.search_recordings("three", 25)
    assert service.clock.now - started >= 2


def test_every_request_shares_one_identified_session(monkeypatch):
    monkeypatch.setattr(musicbrainz, "_session", None)
    first = musicbrainz.session()
    assert first is musicbrainz.session()
    assert first.headers["User-Agent"].startswith("Soundsible/")


def test_a_probe_that_never_left_does_not_start_the_pause_again(service, monkeypatch):
    service.down = True
    for index in range(3):
        with pytest.raises(requests.RequestException):
            musicbrainz.search_recordings(f"song {index}", 25)
    service.down = False
    service.clock.now += 301

    # Somebody else's requests fill the line for longer than this search waits.
    monkeypatch.setattr(musicbrainz, "_next_request", service.clock.now + 60)
    with pytest.raises(TimeoutError):
        musicbrainz.search_recordings("probe", 25)
    monkeypatch.setattr(musicbrainz, "_next_request", 0.0)
    assert musicbrainz.search_recordings("next", 25) == [{"id": "r1"}]


def test_a_timeout_after_waiting_in_our_own_line_is_not_held_against_the_service(service, monkeypatch):
    service.down = True
    for index in range(4):
        monkeypatch.setattr(musicbrainz, "_next_request", service.clock.now + 5)
        with pytest.raises(requests.RequestException):
            musicbrainz.search_recordings(f"song {index}", 25)
    assert len(service.calls) == 4
