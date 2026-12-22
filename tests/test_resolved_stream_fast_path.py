"""The cheap resolution path, and what happens when it stops working.

The direct path is one request to YouTube's player endpoint as a visitor the
station already holds. It leans on things YouTube can withdraw at any time, so
the contract under test is as much about the fallback as about the shortcut:
- the first attempt is the cheap one, and yt-dlp is not touched when it answers,
- a refused visitor is replaced, not reused,
- anything else goes to yt-dlp exactly as it did before there was a shortcut,
- a station whose songs keep missing the shortcut says so in its log.
"""

import sys
from unittest.mock import MagicMock

import pytest

# Same contract as test_youtube_downloader_search: prefer the real dependency
# when it is installed, stub only what is missing, and never stub over a module
# another test already imported for real.
for _module in ("yt_dlp", "mutagen", "mutagen.id3", "mutagen.mp3", "mutagen.flac"):
    if _module in sys.modules:
        continue
    try:
        __import__(_module)
    except Exception:
        sys.modules[_module] = MagicMock()

from shared.downloader import youtube_downloader as yd  # noqa: E402
import yt_dlp  # noqa: E402
from shared.downloader.youtube import innertube, streams, visitors  # noqa: E402

VID = "dQw4w9WgXcQ"
STREAM_URL = "https://cdn.invalid/audio.m4a?expire=99999999999"
DIRECT_URL = "https://cdn.invalid/direct.m4a?expire=99999999999&itag=140"


class _RecordingYDL:
    """Records the options of every yt-dlp instantiation; answers in order."""

    instances: list[dict] = []
    responses: list[object] = []

    def __init__(self, opts):
        self.opts = opts
        type(self).instances.append(opts)

    def __enter__(self):
        return self

    def __exit__(self, *a):
        return False

    def close(self):
        pass

    def extract_info(self, url, download=False):
        index = len(type(self).instances) - 1
        responses = type(self).responses
        answer = responses[index] if index < len(responses) else {"url": STREAM_URL, "vcodec": "none"}
        if isinstance(answer, Exception):
            raise answer
        return answer


class _Player:
    """YouTube's player endpoint: every visitor is served unless named here."""

    def __init__(self):
        self.asked, self.refused, self.error = [], set(), None

    def __call__(self, video_id, visitor):
        self.asked.append(visitor)
        if visitor in self.refused:
            raise innertube.VisitorRejected("YouTube asked this visitor to sign in")
        if self.error:
            raise innertube.InnertubeError(self.error)
        return {
            "videoDetails": {"videoId": video_id, "thumbnail": {"thumbnails": [
                {"url": f"https://i.ytimg.com/vi/{video_id}/hq720.jpg", "width": 1280, "height": 720}]}},
            "streamingData": {"adaptiveFormats": [{
                "itag": 140, "mimeType": "audio/mp4", "averageBitrate": 129_000,
                "contentLength": "3449447", "url": DIRECT_URL,
            }]},
        }


@pytest.fixture
def player(monkeypatch):
    player = _Player()
    issued = iter(f"v{n}" for n in range(1, 100))
    monkeypatch.setattr(innertube, "player", player)
    monkeypatch.setattr(visitors, "_fetch", lambda: next(issued))
    monkeypatch.setattr(visitors, "probe", lambda value, video_id: None)
    return player


@pytest.fixture
def downloader(monkeypatch, tmp_path, player):
    _RecordingYDL.instances = []
    _RecordingYDL.responses = []
    monkeypatch.setattr(yt_dlp, "YoutubeDL", _RecordingYDL)
    monkeypatch.delenv("SOUNDSIBLE_YT_PROXY", raising=False)
    visitors.pool.reset()
    streams.health.reset()
    yield yd.YouTubeDownloader(output_dir=tmp_path)
    visitors.pool.reset()
    streams.health.reset()


def _clients(opts):
    return (opts.get("extractor_args", {}).get("youtube", {}) or {}).get("player_client")


def test_one_player_request_resolves_a_song(downloader, player):
    resolved = downloader.get_resolved_stream(VID)

    assert resolved.url == DIRECT_URL
    assert (resolved.egress, resolved.visitor) == ("direct", "v1")
    assert player.asked == ["v1"]
    assert _RecordingYDL.instances == [], "yt-dlp must not run when the direct path answers"
    assert "v1" not in repr(resolved), "the visitor identifies the station; it stays out of logs"


def test_a_refused_visitor_is_replaced_without_asking_yt_dlp(downloader, player):
    player.refused = {"v1"}

    assert downloader.get_resolved_stream(VID).visitor == "v2"
    assert downloader.get_resolved_stream(VID).visitor == "v2"
    assert player.asked == ["v1", "v2", "v2"]
    assert _RecordingYDL.instances == []


def test_youtube_refusing_every_visitor_falls_back(downloader, player):
    player.refused = {f"v{n}" for n in range(1, 100)}

    resolved = downloader.get_resolved_stream(VID)

    assert resolved.url == STREAM_URL and resolved.visitor is None
    assert len(player.asked) == streams._DIRECT_ATTEMPTS
    assert _clients(_RecordingYDL.instances[0]) == ["default", "android", "ios"]


def test_what_the_direct_path_cannot_play_is_asked_once_and_left_to_yt_dlp(downloader, player):
    """An age limit is not the visitor's fault: another one would hear the same."""
    player.error = "not playable: LOGIN_REQUIRED"

    assert downloader.get_resolved_stream(VID).url == STREAM_URL
    assert player.asked == ["v1"]
    assert visitors.pool.take() == "v1"


def test_without_a_visitor_yt_dlp_runs_as_before(downloader, player, monkeypatch):
    monkeypatch.setattr(visitors, "_fetch", lambda: None)

    assert downloader.get_resolved_stream(VID).url == STREAM_URL
    assert player.asked == []


def test_skip_fast_path_goes_straight_to_the_fallback(downloader, player):
    """The CDN, not extraction, is what refuses a directly resolved URL — only
    the caller that fetched the bytes knows it, and has to say so."""
    assert downloader.get_resolved_stream(VID, skip_fast_path=True).url == STREAM_URL
    assert player.asked == []


def test_relay_egress_is_carried_by_the_cheap_path(downloader, monkeypatch):
    """The CDN signs the resolving address into the URL, so the egress that
    resolved has to travel with the result."""
    monkeypatch.setenv("SOUNDSIBLE_YT_PROXY", "http://relay.invalid:8888")

    resolved = downloader.get_resolved_stream(VID)

    assert resolved.egress == "relay"
    assert resolved.requests_proxies() == {
        "http": "http://relay.invalid:8888",
        "https": "http://relay.invalid:8888",
    }


def test_covers_carried_by_the_direct_answer_are_kept(downloader, monkeypatch):
    from shared.media import artwork_sources

    kept = {}
    monkeypatch.setattr(artwork_sources, "observe", lambda video_id, found: kept.update({video_id: found}))

    downloader.get_resolved_stream(VID)

    assert [cover["url"] for cover in kept[VID]] == [f"https://i.ytimg.com/vi/{VID}/hq720.jpg"]


def test_a_station_that_lost_the_cheap_path_says_so_once(downloader, player, caplog):
    player.error = "YouTube answered HTTP 400"
    for _ in range(streams._Health.WINDOW * 2):
        assert downloader.get_resolved_stream(VID) is not None

    warnings = [record for record in caplog.records if "needed the slow path" in record.message]
    assert len(warnings) == 1
    assert "HTTP 400" in warnings[0].message
    report = streams.stats()
    assert report["direct"]["count"] == 0
    assert report["extracted"]["count"] == streams._Health.WINDOW


def test_installed_js_runtimes_are_forwarded_to_ytdlp(downloader, monkeypatch):
    from shared.downloader.youtube import ytdlp

    monkeypatch.setattr(ytdlp.shutil, "which", lambda name: "/usr/bin/node" if name == "node" else None)

    resolved = downloader.get_resolved_stream(VID, skip_fast_path=True)

    assert resolved is not None
    assert _RecordingYDL.instances[0].get("js_runtimes") == {"node": {}}


def test_catalog_search_soft_deadline_does_not_block_on_stalled_provider(monkeypatch):
    import threading
    import time
    from shared.main.catalog import search as catalog_search

    release = threading.Event()
    monkeypatch.setattr(catalog_search, "_SEARCH_PROVIDER_BUDGET_SEC", 0.15)
    monkeypatch.setattr(catalog_search, "_SEARCH_PROVIDER_HARD_TIMEOUT_SEC", 1.0)
    monkeypatch.setattr(catalog_search, "local_catalog", lambda q, limit: [])
    monkeypatch.setattr(
        catalog_search,
        "_deezer_search",
        lambda q, limit: [{
            "id": "deezer:track:1",
            "type": "track",
            "title": "Lotus",
            "artist": "Soen",
            "source": "deezer",
            "score": 100.0,
        }],
    )
    monkeypatch.setattr(catalog_search, "_deezer_album_search", lambda q, limit: [])
    monkeypatch.setattr(catalog_search, "_musicbrainz_search", lambda q, limit: (release.wait(2.0) and []) or [])
    monkeypatch.setattr(catalog_search, "_youtube_search", lambda q, limit: [])

    started = time.monotonic()
    try:
        body, _ = catalog_search.search("soen lotus", {"all"}, 20)
        elapsed = time.monotonic() - started
    finally:
        release.set()

    assert elapsed < 0.8
    assert any(item["id"] == "deezer:track:1" for item in body["items"])
    assert {"source": "musicbrainz", "error": "timed out"} in body["partial_failures"]


@pytest.mark.parametrize("ipv4,sources", [("true", ["0.0.0.0", "0.0.0.0"]), ("false", ["::", None, "0.0.0.0"])])
def test_a_url_is_asked_for_over_the_family_its_audio_is_fetched_over(downloader, tmp_path, monkeypatch, ipv4, sources):
    """The CDN refuses a URL to any address but the one that asked for it."""
    monkeypatch.setenv("SOUNDSIBLE_YTDLP_FORCE_IPV4", ipv4)
    _RecordingYDL.responses = [{}, {}, {}]
    streams._extracted(VID, type("Cookies", (), {"usable_file": lambda self: str(tmp_path / "cookies.txt")})())
    assert [opts.get("source_address") for opts in _RecordingYDL.instances] == sources
    assert "cookiefile" in _RecordingYDL.instances[0]
