"""The direct calls to YouTube's JSON API: what is taken from an answer, and
every answer that must send the caller to yt-dlp instead."""

import threading
from http.server import BaseHTTPRequestHandler, HTTPServer

import pytest
import requests

from shared.downloader.youtube import innertube

VID = "dQw4w9WgXcQ"


class _Response:
    def __init__(self, body, status=200):
        self.status_code, self._body = status, body

    def json(self):
        if isinstance(self._body, Exception):
            raise self._body
        return self._body


class _Session:
    """Answers POSTs in order and remembers what was asked."""

    def __init__(self, *answers):
        self.answers, self.calls = list(answers), []

    def post(self, url, **kwargs):
        self.calls.append((url, kwargs))
        answer = self.answers.pop(0)
        if isinstance(answer, Exception):
            raise answer
        return answer


@pytest.fixture
def youtube(monkeypatch):
    monkeypatch.delenv("SOUNDSIBLE_YT_PROXY", raising=False)

    def answering(*answers):
        session = _Session(*answers)
        monkeypatch.setattr(innertube, "session", lambda: session)
        return session

    return answering


def _audio(itag, mime, kbps, *, xtags="", size=3_000_000, **extra):
    url = f"https://r1.googlevideo.invalid/videoplayback?itag={itag}" + (f"&xtags={xtags}" if xtags else "")
    return {"itag": itag, "mimeType": mime, "averageBitrate": kbps * 1000,
            "contentLength": str(size), "url": url, **extra}


def _playable(formats=(), video_id=VID, **status):
    return {
        "playabilityStatus": {"status": "OK", **status},
        "videoDetails": {"videoId": video_id},
        "streamingData": {"adaptiveFormats": list(formats)},
    }


AAC = "audio/mp4; codecs=\"mp4a.40.2\""
OPUS = "audio/webm; codecs=\"opus\""


# ── Player ───────────────────────────────────────────────────────────────────


def test_the_visitor_is_stated_in_the_request(youtube):
    session = youtube(_Response(_playable()))

    innertube.player(VID, "CgtWaXNpdG9y")

    url, sent = session.calls[0]
    assert url.startswith("https://www.youtube.com/youtubei/v1/player")
    assert sent["json"]["videoId"] == VID
    assert sent["json"]["context"]["client"]["visitorData"] == "CgtWaXNpdG9y"
    assert sent["json"]["context"]["client"]["clientName"] == "VISIONOS"
    assert sent["headers"]["X-Goog-Visitor-Id"] == "CgtWaXNpdG9y"
    assert sent["proxies"] is None


def test_the_request_goes_through_the_relay(youtube, monkeypatch):
    monkeypatch.setenv("SOUNDSIBLE_YT_PROXY", "http://relay.invalid:8888")
    session = youtube(_Response(_playable()))

    innertube.player(VID, "v")

    assert session.calls[0][1]["proxies"] == {
        "http": "http://relay.invalid:8888", "https": "http://relay.invalid:8888",
    }


def test_a_bot_check_blames_the_visitor(youtube):
    youtube(_Response({"playabilityStatus": {
        "status": "LOGIN_REQUIRED", "reason": "Sign in to confirm you’re not a bot",
    }}))

    with pytest.raises(innertube.VisitorRejected):
        innertube.player(VID, "v")


@pytest.mark.parametrize("answer", [
    _Response({"playabilityStatus": {"status": "LOGIN_REQUIRED", "reason": "Sign in to confirm your age"}}),
    _Response({"playabilityStatus": {"status": "UNPLAYABLE"}}),
    _Response(_playable(video_id="anotherVid1")),
    _Response({}, status=429),
    _Response(ValueError("not json")),
    _Response(["not", "a", "document"]),
    requests.ReadTimeout(),
], ids=["age", "unplayable", "other-video", "http-429", "not-json", "not-an-object", "timeout"])
def test_any_other_trouble_is_left_to_yt_dlp(youtube, answer):
    youtube(answer)

    with pytest.raises(innertube.InnertubeError) as failure:
        innertube.player(VID, "v")
    assert not isinstance(failure.value, innertube.VisitorRejected)


def test_a_connection_that_died_while_idle_is_replaced_once(youtube):
    session = youtube(requests.ConnectionError("reset"), _Response(_playable()))
    innertube.player(VID, "v")
    assert len(session.calls) == 2

    youtube(requests.ConnectionError("reset"), requests.ConnectionError("reset"))
    with pytest.raises(innertube.InnertubeError):
        innertube.player(VID, "v")


def test_the_session_keeps_no_cookies():
    """A cookie would be a second identity beside the visitor the caller chose."""
    seen = []

    class _Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            seen.append(self.headers.get("Cookie"))
            self.send_response(204)
            self.send_header("Set-Cookie", "VISITOR_INFO1_LIVE=abc")
            self.end_headers()

        def log_message(self, *args):
            pass

    server = HTTPServer(("127.0.0.1", 0), _Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        session = innertube.new_session()
        session.trust_env = False
        for _ in range(2):
            session.get(f"http://127.0.0.1:{server.server_port}/", timeout=5)
    finally:
        server.shutdown()
        server.server_close()
    assert seen == [None, None]


# ── Choosing the audio ───────────────────────────────────────────────────────


def _picked(*formats):
    return innertube.pick_audio(_playable(formats))["itag"]


def test_the_format_order_matches_the_yt_dlp_selector():
    low, aac = _audio(139, AAC, 49), _audio(140, AAC, 129)
    opus = _audio(251, OPUS, 140)
    assert _picked(low, opus, aac) == 140
    assert _picked(opus, _audio(250, OPUS, 70)) == 251
    # Nothing inside the bands: the smallest of each container.
    assert _picked(_audio(141, AAC, 256), _audio(142, AAC, 320)) == 141
    assert _picked(_audio(141, AAC, 256), opus) == 251


def test_the_original_track_wins_over_dubs_and_compressed_copies():
    dub = _audio(140, AAC, 129.5, xtags="acont%3Ddubbed-auto%3Alang%3Den-US")
    original = _audio(140, AAC, 129.1, xtags="acont%3Doriginal%3Alang%3Des")
    compressed = _audio(140, AAC, 129.9, xtags="drc%3D1")
    chosen = innertube.pick_audio(_playable([dub, compressed, original]))
    assert "original" in chosen["url"]
    plain = _audio(140, AAC, 129)
    assert innertube.pick_audio(_playable([compressed, plain])) is plain


@pytest.mark.parametrize("formats", [
    [],
    [{"itag": 137, "mimeType": "video/mp4", "url": "https://x.invalid", "contentLength": "1", "bitrate": 1}],
    [{**_audio(140, AAC, 129), "url": None}],
    [{**_audio(140, AAC, 129), "contentLength": None}],
], ids=["none", "video-only", "needs-a-signature", "live"])
def test_no_usable_audio_is_an_error_not_a_guess(formats):
    with pytest.raises(innertube.InnertubeError):
        innertube.pick_audio(_playable(formats))


# ── Search ───────────────────────────────────────────────────────────────────


def _runs(*texts):
    return {"runs": [{"text": text} for text in texts]}


def test_video_search_reads_rows_wherever_the_page_puts_them(youtube):
    row = {
        "videoId": VID, "title": _runs("Never Gonna ", "Give You Up"),
        "longBylineText": _runs("Rick Astley"), "lengthText": {"simpleText": "3:33"},
        "viewCountText": {"simpleText": "1,234,567 views"},
        "thumbnail": {"thumbnails": [{"url": "https://i.ytimg.com/vi/x/hq720.jpg", "width": 720, "height": 404}]},
    }
    live = {"videoId": "liveVideo01", "title": _runs("Radio"), "ownerText": _runs("Station")}
    session = youtube(_Response({"contents": {"a": [{"b": {"videoRenderer": row}}, {"videoRenderer": live},
                                                    {"videoRenderer": {"title": _runs("no id")}}]}}))

    found = innertube.search_videos("rick astley")

    assert session.calls[0][1]["json"]["query"] == "rick astley"
    assert [entry["id"] for entry in found] == [VID, "liveVideo01"]
    assert found[0]["title"] == "Never Gonna Give You Up"
    assert (found[0]["channel"], found[0]["duration"], found[0]["view_count"]) == ("Rick Astley", 213, 1234567)
    assert found[1]["duration"] is None


def test_song_search_names_every_performer_and_the_album(youtube):
    def link(text, page):
        return {"text": text, "navigationEndpoint": {"browseEndpoint": {
            "browseEndpointContextSupportedConfigs": {"browseEndpointContextMusicConfig": {"pageType": page}}}}}

    def column(*runs):
        return {"musicResponsiveListItemFlexColumnRenderer": {"text": {"runs": list(runs)}}}

    youtube(_Response({"contents": [{"musicResponsiveListItemRenderer": {
        "flexColumns": [
            column({"text": "Bohemian Rhapsody", "navigationEndpoint": {"watchEndpoint": {"videoId": VID}}}),
            column(link("Queen", "MUSIC_PAGE_TYPE_ARTIST"), {"text": " & "},
                   link("David Bowie", "MUSIC_PAGE_TYPE_ARTIST"), {"text": " • "},
                   link("A Night at the Opera", "MUSIC_PAGE_TYPE_ALBUM"), {"text": " • "}, {"text": "5:55"}),
        ],
    }}]}))

    assert innertube.search_songs("queen") == [{
        "id": VID, "title": "Bohemian Rhapsody", "artists": ["Queen", "David Bowie"],
        "channel": "Queen, David Bowie", "album": "A Night at the Opera", "duration": 355, "thumbnails": [],
    }]


def test_a_page_without_results_is_an_error_so_yt_dlp_is_asked(youtube):
    youtube(_Response({"error": {}}))
    with pytest.raises(innertube.InnertubeError):
        innertube.search_videos("x")


def test_every_client_the_calls_use_is_still_described_by_yt_dlp():
    """The descriptions come from yt-dlp. An upgrade that renames one must fail
    here, not send every listener down the slow path."""
    for name in (innertube.PLAYER_CLIENT, "web", "web_music"):
        assert innertube._client(name)["clientVersion"]


@pytest.mark.parametrize("answer", [
    {**_playable(), "videoDetails": "nothing like before"},
    _playable(["not a format"]),
    _playable([_audio(140, AAC, 128, averageBitrate="fast")]),
    _playable([{**_audio(140, AAC, 128), "averageBitrate": {"kbps": 128}}]),
], ids=["details", "formats", "bitrate", "bitrate-object"])
def test_a_document_of_another_shape_sends_the_caller_to_yt_dlp(youtube, answer):
    youtube(_Response(answer))
    with pytest.raises(innertube.InnertubeError):
        innertube.pick_audio(innertube.player(VID, "v"))
