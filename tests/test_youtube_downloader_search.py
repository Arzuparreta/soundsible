from pathlib import Path
import sys
from unittest.mock import MagicMock

# These deps are required by the production code path under test, but not by
# this specific module's assertions. If they are installed in the test
# environment they take precedence; otherwise fall back to a MagicMock stub so
# CI without them can still run search/preview tests. We deliberately avoid
# stubbing *over* an already-loaded real module so unrelated tests that
# import mutagen (e.g., player.library → shared.media.audio_files) keep working.
for _module in ("yt_dlp", "mutagen", "mutagen.id3", "mutagen.mp3", "mutagen.flac"):
    if _module in sys.modules:
        continue
    try:
        __import__(_module)
    except Exception:
        sys.modules[_module] = MagicMock()

from shared.downloader import youtube_downloader as yd
import yt_dlp  # noqa: E402
import pytest  # noqa: E402
from shared.downloader.youtube import innertube, search, ytdlp  # noqa: E402


@pytest.fixture(autouse=True)
def no_remembered_searches():
    """`conftest` keeps YouTube's own API out of reach, so a search here is
    yt-dlp's unless a test says otherwise."""
    search._search_results.clear()


def _stream_url(downloader, video_id):
    resolved = downloader.get_resolved_stream(video_id)
    return resolved.url if resolved else None


class _FakeYoutubeDL:
    def __init__(self, opts):
        self.opts = opts

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc, tb):
        return False

    def extract_info(self, search_input, download=False):
        assert "music.youtube.com/search" in search_input
        return {
            "entries": [
                {
                    "id": "bSnlKl_PoQU",
                    "title": "Bohemian Rhapsody",
                    "url": "https://music.youtube.com/watch?v=bSnlKl_PoQU",
                }
            ]
        }


def test_ytmusic_search_enriches_flat_entries_with_artist(monkeypatch, tmp_path):
    """The creator comes from oembed, not from a full extraction.

    YouTube Music returns ids and titles only, so every row needs a creator
    filled in. Doing it with `extract_info` measured 5.2 s for eight rows and
    was the bulk of a cold resolve; oembed answers the same question for eight
    rows in ~120 ms. It carries no duration, and nothing here pretends
    otherwise — callers that score candidates ask `search_match_candidates`,
    whose search returns durations of its own.
    """
    monkeypatch.setattr(yt_dlp, "YoutubeDL", _FakeYoutubeDL)
    downloader = yd.YouTubeDownloader(output_dir=Path(tmp_path))
    monkeypatch.setattr(
        downloader,
        "peek_brief",
        lambda video_id: (_ for _ in ()).throw(AssertionError("enrichment must not extract")),
    )
    asked = []

    def fake_oembed(video_id):
        asked.append(video_id)
        return "Queen - Topic"

    monkeypatch.setattr(search, "oembed_creator", fake_oembed)

    results = downloader.search_youtube("bohemian rhapsody", max_results=1, use_ytmusic=True)

    assert asked == ["bSnlKl_PoQU"]
    assert len(results) == 1
    assert results[0]["channel"] == "Queen - Topic"
    assert results[0]["artist"] == "Queen"
    assert results[0]["source_artist"] == "Queen - Topic"
    assert results[0]["playback_source_kind"] == "official_audio"
    assert results[0]["duration"] == 0



def test_ytmusic_search_can_skip_blocking_artist_enrichment(monkeypatch, tmp_path):
    monkeypatch.setattr(yt_dlp, "YoutubeDL", _FakeYoutubeDL)

    downloader = yd.YouTubeDownloader(output_dir=Path(tmp_path))
    monkeypatch.setattr(
        downloader,
        "peek_brief",
        lambda video_id: (_ for _ in ()).throw(AssertionError("peek_brief should not run")),
    )

    results = downloader.search_youtube(
        "bohemian rhapsody",
        max_results=1,
        use_ytmusic=True,
        enrich_missing=False,
    )

    assert results[0]["id"] == "bSnlKl_PoQU"
    assert results[0]["artist"] == ""


def test_download_profile_uses_bounded_network_resilience(monkeypatch):
    monkeypatch.delenv("SOUNDSIBLE_YTDLP_SOCKET_TIMEOUT", raising=False)
    monkeypatch.delenv("SOUNDSIBLE_YTDLP_HTTP_CHUNK_SIZE", raising=False)
    monkeypatch.delenv("SOUNDSIBLE_YTDLP_RETRY_SLEEP", raising=False)

    args = ytdlp.download_resilience_args()

    assert args == [
        "--socket-timeout",
        "30",
        "--http-chunk-size",
        "10M",
        "--retry-sleep",
        "http:exp=1:20",
        "--retry-sleep",
        "fragment:exp=1:20",
    ]


def test_download_profile_honors_environment_overrides(monkeypatch):
    monkeypatch.setenv("SOUNDSIBLE_YTDLP_SOCKET_TIMEOUT", "45")
    monkeypatch.setenv("SOUNDSIBLE_YTDLP_HTTP_CHUNK_SIZE", "4M")
    monkeypatch.setenv("SOUNDSIBLE_YTDLP_RETRY_SLEEP", "linear=2:10")

    args = ytdlp.download_resilience_args()

    assert args == [
        "--socket-timeout",
        "45",
        "--http-chunk-size",
        "4M",
        "--retry-sleep",
        "http:linear=2:10",
        "--retry-sleep",
        "fragment:linear=2:10",
    ]


def test_audio_selector_never_falls_back_to_unrestricted_best_video():
    assert ytdlp.YDL_FORMAT_AUDIO == (
        "bestaudio[ext=m4a]/bestaudio[ext=webm]/bestaudio/worst[acodec!=none]"
    )
    assert "/best/" not in ytdlp.YDL_FORMAT_AUDIO


def test_audio_selector_preview_tier_prefers_low_bitrate_audio_first():
    """The preview selector must lead with abr-banded audio so the engine
    moves the fewest bytes possible on a preview click, while still
    containing the full fallback chain so any video resolves."""
    preview = ytdlp.YDL_FORMAT_AUDIO_PREVIEW
    parts = [p for p in preview.split("/") if p]
    assert parts[0].startswith("bestaudio[ext=m4a][abr<=130]")
    assert parts[1].startswith("bestaudio[ext=webm][abr<=170]")
    # The fallback chain must still include every selector used by the
    # download-tier YDL_FORMAT_AUDIO so a video never fails to resolve.
    for required in [
        "worstaudio[ext=m4a]",
        "worstaudio[ext=webm]",
        "worst[acodec!=none]",
        "bestaudio[ext=m4a]",
        "bestaudio[ext=webm]",
        "bestaudio",
    ]:
        assert required in preview
    assert parts[-1] == "worst[acodec!=none]"
    # And never degrade to a stream that bundles video.
    assert "/best/" not in preview


def test_resolved_stream_returns_direct_url_from_extract_info_in_process(monkeypatch, tmp_path):
    """Cold-path in-process resolution: extract_info() returns a dict with a
    'url' field, and get_resolved_stream returns it without spawning a subprocess."""
    captured_opts = {}

    class _YDL:
        def __init__(self, opts):
            self.opts = opts
            captured_opts.update(opts)

        def __enter__(self):
            return self

        def __exit__(self, exc_type, exc, tb):
            return False

        def extract_info(self, url, download=False):
            assert url == "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
            assert download is False
            assert self.opts["format"] == ytdlp.YDL_FORMAT_AUDIO_PREVIEW
            return {
                "id": "dQw4w9WgXcQ",
                "title": "Never Gonna Give You Up",
                "url": "https://rr.googlevideo.com/preview/audio",
            }

    monkeypatch.setattr(yt_dlp, "YoutubeDL", _YDL)
    monkeypatch.delenv("SOUNDSIBLE_YT_PROXY", raising=False)

    downloader = yd.YouTubeDownloader(output_dir=Path(tmp_path))

    url = _stream_url(downloader, "dQw4w9WgXcQ")

    assert url == "https://rr.googlevideo.com/preview/audio"
    # Noplaylist + quiet + no_warnings must be present so the extractor stays
    # focused on a single video and silent.
    assert captured_opts.get("noplaylist") is True
    assert captured_opts.get("quiet") is True
    assert captured_opts.get("no_warnings") is True


def test_resolved_stream_reads_url_from_requested_formats_when_top_level_missing(monkeypatch, tmp_path):
    """When the chosen URL lives under `requested_formats` (typical when yt-dlp
    separates muxed streams), get_resolved_stream walks it instead of returning None."""

    class _YDL:
        def __init__(self, opts):
            self.opts = opts

        def __enter__(self):
            return self

        def __exit__(self, exc_type, exc, tb):
            return False

        def extract_info(self, url, download=False):
            return {
                "id": "dQw4w9WgXcQ",
                "requested_formats": [
                    {"format_id": "140", "url": "https://rr.googlevideo.com/aac"},
                ],
            }

    monkeypatch.setattr(yt_dlp, "YoutubeDL", _YDL)
    monkeypatch.delenv("SOUNDSIBLE_YT_PROXY", raising=False)

    downloader = yd.YouTubeDownloader(output_dir=Path(tmp_path))
    assert _stream_url(downloader, "dQw4w9WgXcQ") == "https://rr.googlevideo.com/aac"


def test_resolved_stream_returns_none_for_format_not_available(monkeypatch, tmp_path):
    """A 'Requested format is not available' error should be swallowed as a
    soft failure (None), not propagated through the __ERROR__ sentinel."""

    class _RaisingYDL:
        def __init__(self, opts):
            self.opts = opts

        def __enter__(self):
            return self

        def __exit__(self, exc_type, exc, tb):
            return False

        def extract_info(self, url, download=False):
            raise Exception("Requested format is not available for this video")

    monkeypatch.setattr(yt_dlp, "YoutubeDL", _RaisingYDL)
    monkeypatch.delenv("SOUNDSIBLE_YT_PROXY", raising=False)

    downloader = yd.YouTubeDownloader(output_dir=Path(tmp_path))
    assert _stream_url(downloader, "dQw4w9WgXcQ") is None


def test_resolved_stream_rejects_empty_or_none_video_id(tmp_path):
    downloader = yd.YouTubeDownloader(output_dir=Path(tmp_path))
    assert _stream_url(downloader, "") is None
    assert _stream_url(downloader, None) is None  # type: ignore[arg-type]


def test_resolved_stream_uses_proxy_first_when_set(monkeypatch, tmp_path):
    """With SOUNDSIBLE_YT_PROXY set the first attempt must spawn with proxy
    in opts and the subsequent ipv4 default must not be reached."""
    seen = []

    class _YDL:
        def __init__(self, opts):
            self.opts = opts

        def __enter__(self):
            return self

        def __exit__(self, exc_type, exc, tb):
            return False

        def extract_info(self, url, download=False):
            seen.append(self.opts.get("proxy"))
            return {
                "id": "dQw4w9WgXcQ",
                "url": f"https://rr.googlevideo.com/proxy-hit/{len(seen)}",
            }

    monkeypatch.setattr(yt_dlp, "YoutubeDL", _YDL)
    monkeypatch.setenv("SOUNDSIBLE_YT_PROXY", "http://residential.invalid:8080")

    downloader = yd.YouTubeDownloader(output_dir=Path(tmp_path))
    url = _stream_url(downloader, "dQw4w9WgXcQ")

    assert url == "https://rr.googlevideo.com/proxy-hit/1"
    assert seen == ["http://residential.invalid:8080"]  # stopped at attempt 1


def test_cookie_fallback_only_handles_authentication_and_format_failures():
    assert ytdlp.should_retry_with_cookies("ERROR: Sign in to confirm your age")
    assert ytdlp.should_retry_with_cookies("ERROR: HTTP Error 403: Forbidden")
    assert ytdlp.should_retry_with_cookies("Requested format is not available")
    assert not ytdlp.should_retry_with_cookies(
        "Got error: 137 bytes read, 10400093 more expected"
    )


class _RecordingYoutubeDL:
    """Records every extract_info invocation and returns the next prepared
    response. Asserts on the URL it was called with so tests can verify the
    new attempt order: RD mix flat FIRST, then YTMusic search, then RD full."""

    def __init__(self, responses):
        self.opts = None
        self._responses = list(responses)
        self.calls = []
        self.urls = []

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc, tb):
        return False

    def extract_info(self, search_input, download=False):
        self.urls.append(search_input)
        self.calls.append(search_input)
        if not self._responses:
            return {}
        return self._responses.pop(0)


def test_get_related_videos_tries_rd_mix_flat_first(monkeypatch, tmp_path):
    """Attempt 1 must be the RD mix flat extract (one yt-dlp call, no fan-out)."""
    instances = []

    class _YDL(_RecordingYoutubeDL):
        def __init__(self, opts):
            super().__init__([{
                "entries": [
                    {"id": "relA1BcdEfG", "title": "Rel One", "duration": 200, "thumbnail": "t"},
                ],
            }])
            self.opts = opts
            instances.append(self)

    monkeypatch.setattr(yt_dlp, "YoutubeDL", _YDL)

    downloader = yd.YouTubeDownloader(output_dir=Path(tmp_path))
    # Disable cookies to keep the first attempt's opts predictable.
    downloader.cookie_file = None
    downloader.cookie_browser = None

    results = downloader.get_related_videos("seedxxxxxxX", max_results=5)

    assert results and results[0]["id"] == "relA1BcdEfG"
    # Only one yt-dlp invocation; first URL is the RD mix.
    assert len(instances) == 1
    assert instances[0].urls == [
        "https://www.youtube.com/watch?v=seedxxxxxxX&list=RDseedxxxxxxX&start_radio=1"
    ]
    # And flat extraction was requested.
    assert instances[0].opts.get("extract_flat") == "in_playlist"
    assert instances[0].opts.get("playlistend") == 5
    assert instances[0].opts.get("lazy_playlist") is True


def test_related_playlist_does_not_enumerate_past_requested_limit(monkeypatch, tmp_path):
    def entries():
        for _ in range(5):
            yield {"id": "relA1BcdEfG", "title": "Related"}
        raise AssertionError("enumerated an unused related song")

    class YDL(_RecordingYoutubeDL):
        def __init__(self, opts):
            super().__init__([{"entries": entries()}])

    monkeypatch.setattr(yt_dlp, "YoutubeDL", YDL)
    downloader = yd.YouTubeDownloader(output_dir=Path(tmp_path))
    assert len(downloader.get_related_videos("seedxxxxxxX", max_results=5)) == 5


def test_get_related_videos_falls_back_to_ytmusic_search_when_rd_mix_empty(monkeypatch, tmp_path):
    """When the RD mix flat extract returns no entries, the fallback is a
    YTMusic search; with enrich=False, search_youtube must NOT issue the
    per-item peek_brief fan-out."""
    instances = []
    # Each yt-dlp instantiation gets the next scheduled response (instance #1 =
    # RD mix flat empty, instance #2 = YTMusic search hit).
    queue = [
        {"entries": []},
        {
            "entries": [
                {"id": "ytmFallback01", "title": "Fallback", "duration": 180, "thumbnail": "t"},
            ],
        },
    ]

    class _YDL:
        def __init__(self, opts):
            self.opts = opts
            self.urls = []
            self._response = queue.pop(0)
            instances.append(self)

        def __enter__(self):
            return self

        def __exit__(self, exc_type, exc, tb):
            return False

        def extract_info(self, url, download=False):
            self.urls.append(url)
            return self._response

    monkeypatch.setattr(yt_dlp, "YoutubeDL", _YDL)

    downloader = yd.YouTubeDownloader(output_dir=Path(tmp_path))
    downloader.cookie_file = None
    downloader.cookie_browser = None

    # peek_brief must NOT be called when enrich=False.
    def _no_peek(*a, **k):
        raise AssertionError("peek_brief should not run when enrich=False")

    monkeypatch.setattr(downloader, "peek_brief", _no_peek)
    # _peek_video_metadata runs in the fallback — make it return metadata so the search query is built.
    monkeypatch.setattr(
        search,
        "peek_video_metadata",
        lambda url, cookies: {"track": "Seed Title", "channel": "Seed Artist"},
    )

    # The surface is configurable and no longer defaults to YouTube Music, so
    # this test asks for the branch its name describes rather than inheriting it.
    monkeypatch.setenv("SOUNDSIBLE_YT_SEARCH_SOURCE", "ytmusic")

    results = downloader.get_related_videos("seedxxxxxxX", max_results=5, enrich=False)

    assert results and results[0]["id"] == "ytmFallback01"
    # First call was RD flat, second was YTMusic search.
    assert len(instances) == 2
    assert "music.youtube.com/search" in instances[1].urls[0]


def test_search_and_mix_preserve_explicit_performer_with_one_extraction(monkeypatch, tmp_path):
    calls = []

    class Extractor(_FakeYoutubeDL):
        def extract_info(self, url, download=False):
            calls.append(url)
            return {'entries': [{'id': '43S_qfT6vpo', 'title': 'La vereda de la puerta de atrás',
                                 'artist': 'Extremoduro', 'channel': 'Warner Music Spain', 'duration': 244}]}

    monkeypatch.setattr(yt_dlp, 'YoutubeDL', Extractor)
    downloader = yd.YouTubeDownloader(output_dir=tmp_path)
    for result in [downloader.search_youtube('Extremoduro', use_ytmusic=False, enrich_missing=False),
                   downloader.get_related_videos('43S_qfT6vpo', enrich=False)]:
        assert result[0]['artist'] == 'Extremoduro'
        assert result[0]['channel'] == 'Warner Music Spain'
        assert result[0]['artist_metadata_explicit'] is True
    assert len(calls) == 2


def test_match_scoring_still_receives_original_upload_title(monkeypatch, tmp_path):
    downloader = yd.YouTubeDownloader(output_dir=tmp_path)
    monkeypatch.setattr(search, 'search_youtube', lambda *args, **kwargs: [{
        'id': '43S_qfT6vpo', 'title': 'Song', 'source_title': 'Artist - Song (Official Video)',
        'channel': 'Artist', 'artist': 'Artist',
    }])
    assert downloader.search_match_candidates('Artist', 'Song')[0]['title'] == 'Artist - Song (Official Video)'


_VIDEO = {
    "id": "fJ9rUzIMcZQ", "title": "Queen – Bohemian Rhapsody (Official Video)",
    "channel": "Queen Official", "uploader": "Queen Official", "duration": 360, "view_count": 10,
    "thumbnails": [{"url": "https://i.ytimg.com/vi/fJ9rUzIMcZQ/hq720.jpg", "width": 720, "height": 404}],
}
_SONG = {
    "id": "8lbGTPi60TA", "title": "Song", "artists": ["Björk", "Rosalía"], "channel": "Björk, Rosalía",
    "album": "Record", "duration": 200,
    "thumbnails": [{"url": "https://yt3.googleusercontent.com/x=w120-h120", "width": 120, "height": 120}],
}


def _no_ytdlp(monkeypatch):
    def forbidden(*args, **kwargs):
        raise AssertionError("yt-dlp must not run")

    monkeypatch.setattr(yt_dlp, "YoutubeDL", forbidden)


def test_plain_search_asks_youtube_directly_and_keeps_the_row_shape(monkeypatch):
    _no_ytdlp(monkeypatch)
    monkeypatch.setattr(innertube, "search_videos", lambda query: [_VIDEO, {**_VIDEO, "id": "aaaaaaaaaaa"}])

    # Configured cookies do not send a public search back through yt-dlp.
    rows = search.search_youtube("queen", ytdlp.Cookies(browser="firefox"), max_results=1, use_ytmusic=False)

    assert len(rows) == 1
    assert set(rows[0]) == set(search._search_row(_VIDEO))
    assert rows[0]["title"] == "Bohemian Rhapsody"
    assert rows[0]["duration"] == 360
    assert rows[0]["thumbnail"] == "https://i.ytimg.com/vi/fJ9rUzIMcZQ/hq720.jpg"
    assert rows[0]["artist_metadata_explicit"] is False


def test_music_search_states_its_performers_as_metadata(monkeypatch):
    _no_ytdlp(monkeypatch)
    monkeypatch.setattr(innertube, "search_songs", lambda query: [_SONG])
    monkeypatch.setattr(search, "oembed_creator", lambda video_id: pytest.fail("the performers are already known"))

    [row] = search.search_youtube("song", ytdlp.Cookies(), use_ytmusic=True)

    assert row["artists"] == ["Björk", "Rosalía"]
    assert row["artist_metadata_explicit"] is True
    assert row["album"] == "Record" and row["duration"] == 200
    assert "googleusercontent" not in row["thumbnail"], "a 120-pixel image is not a cover"


@pytest.mark.parametrize("answer", ["error", "empty", "deep"])
def test_a_direct_search_that_cannot_answer_falls_back_to_ytdlp(monkeypatch, answer):
    def direct(query):
        if answer == "error":
            raise innertube.InnertubeError("HTTP 429")
        assert answer == "empty", "one page cannot stand in for fifty rows"
        return []

    asked = []

    class Extractor(_FakeYoutubeDL):
        def extract_info(self, search_input, download=False):
            asked.append((search_input, self.opts.get("cookiesfrombrowser")))
            return {"entries": [_VIDEO]}

    monkeypatch.setattr(innertube, "search_videos", direct)
    monkeypatch.setattr(yt_dlp, "YoutubeDL", Extractor)
    size = 50 if answer == "deep" else 25

    rows = search.search_youtube("queen", ytdlp.Cookies(browser="firefox"), max_results=size, use_ytmusic=False)

    assert [row["id"] for row in rows] == [_VIDEO["id"]]
    assert asked == [(f"ytsearch{size}:queen", ("firefox", None, None, None))]


def test_a_song_found_only_on_youtube_music_keeps_its_own_length(monkeypatch):
    """The Music fallback of matching needs no extraction when the length came with
    the row, and accepts a request that names one of several credited performers."""
    _no_ytdlp(monkeypatch)
    monkeypatch.setattr(innertube, "search_videos", lambda query: [])
    monkeypatch.setattr(search, "_extracted_search", lambda *args: [])
    monkeypatch.setattr(innertube, "search_songs", lambda query: [_SONG])
    monkeypatch.setattr(search, "peek_brief", lambda *args: pytest.fail("the length is already known"))

    [row] = search.search_match_candidates("Björk", "Song", ytdlp.Cookies())

    assert row["id"] == _SONG["id"] and row["duration"] == 200
