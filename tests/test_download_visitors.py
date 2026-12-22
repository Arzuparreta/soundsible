"""Downloads ask YouTube as a visitor the station has verified."""

from __future__ import annotations

import pytest

from shared.downloader.youtube import download, visitors
from shared.downloader.youtube.ytdlp import Cookies

URL = "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
REFUSED = (1, "ERROR: unable to download video data: HTTP Error 403: Forbidden")


@pytest.fixture
def launched(monkeypatch):
    """Each yt-dlp call as the extractor arguments it was given; answers from a queue."""
    calls: list[list[str]] = []
    answers: list = []

    def run(args, *, cwd, **_):
        calls.append(args)
        answer = answers.pop(0) if answers else (1, "requested format is not available")
        if isinstance(answer, int):
            template = args[args.index("-o") + 1]
            with open(template.replace("%(ext)s", "m4a"), "wb") as out:
                out.write(b"\0" * answer)
            return 0, ""
        return answer

    monkeypatch.setattr("shared.process_runner.run", run)
    monkeypatch.setattr(download, "audio_only", lambda path: path)
    run.calls, run.answers = calls, answers
    return run


@pytest.fixture
def pool(monkeypatch):
    values = iter(["visitor-1", "visitor-2", "visitor-3", "visitor-4"])
    monkeypatch.setattr(visitors, "_fetch", lambda: next(values, None))
    return visitors.pool


def visitor_of(args):
    given = args[args.index("--extractor-args") + 1]
    return given.partition(";visitor_data=")[2] or None


def test_a_download_uses_the_stations_visitor_and_vouches_for_it(tmp_path, launched, pool):
    launched.answers.append(3 * 1024 * 1024)

    path = download.download_audio(URL, tmp_path, Cookies(), "high")

    assert path.stat().st_size == 3 * 1024 * 1024
    assert [visitor_of(args) for args in launched.calls] == ["visitor-1"]
    assert pool.stats()["ready"] == 1


def test_a_file_shorter_than_the_limit_proves_nothing(tmp_path, launched, pool):
    launched.answers.append(200_000)

    download.download_audio(URL, tmp_path, Cookies(), "high")

    assert pool.stats()["ready"] == 0


def test_a_limited_visitor_is_replaced_and_the_download_repeated(tmp_path, launched, pool):
    launched.answers.extend([REFUSED, 3 * 1024 * 1024])

    download.download_audio(URL, tmp_path, Cookies(), "high")

    assert [visitor_of(args) for args in launched.calls] == ["visitor-1", "visitor-2"]
    assert pool.stats()["limited"] == 1
    assert pool.take() == "visitor-2"


def test_a_failure_that_is_not_the_visitors_does_not_cost_it(tmp_path, launched, pool):
    launched.answers.append((1, "ERROR: Video unavailable"))

    with pytest.raises(Exception):
        download.download_audio(URL, tmp_path, Cookies(), "high")

    assert [visitor_of(args) for args in launched.calls] == ["visitor-1", "visitor-1"]
    assert "-x" in launched.calls[1]
    assert pool.stats()["limited"] == 0


def test_an_account_is_never_mixed_with_an_anonymous_visitor(tmp_path, launched, pool, monkeypatch):
    launched.answers.append((1, "ERROR: Sign in to confirm you're not a bot"))
    monkeypatch.setattr(Cookies, "cli_args", lambda self: ["--cookies", "jar.txt"])

    with pytest.raises(Exception):
        download.download_audio(URL, tmp_path, Cookies(), "high")

    signed_in = [args for args in launched.calls if "--cookies" in args]
    assert signed_in
    assert [visitor_of(args) for args in signed_in] == [None] * len(signed_in)


def test_with_the_pool_resting_yt_dlp_draws_its_own(tmp_path, launched, monkeypatch):
    monkeypatch.setattr(visitors, "_fetch", lambda: None)
    launched.answers.append(3 * 1024 * 1024)

    download.download_audio(URL, tmp_path, Cookies(), "high")

    assert [visitor_of(args) for args in launched.calls] == [None]
