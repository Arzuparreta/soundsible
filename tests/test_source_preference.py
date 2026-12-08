"""Prefer the artist's own upload over somebody else's repost of it.

An official video and a lyrics reupload of the same recording agree on the
same things: title, artist, running time. Both are this track, so they land in
the same category. Which upload to keep is a separate question, settled only
among candidates of that category: the artist's own upload first, then a plain
upload before a repackaging. It never lifts a worse match over a better one.
"""

import pytest

from shared.resolution_confidence import (
    best_candidate,
    classify_confidence,
    is_official_source,
    assess_candidate,
)

OFFICIAL = {"title": "Coldplay - Yellow (Official Video)", "channel": "Coldplay", "duration": 273}
LYRICS = {"title": "Coldplay - Yellow (Lyrics)", "channel": "LyricLandia", "duration": 269}


def test_the_official_upload_is_preferred_to_the_reupload():
    assert assess_candidate("Coldplay", "Yellow", 269, OFFICIAL) == assess_candidate("Coldplay", "Yellow", 269, LYRICS)

    best, _, _, _ = best_candidate("Coldplay", "Yellow", 269, [LYRICS, OFFICIAL])

    assert best is OFFICIAL


def test_the_official_upload_is_chosen_over_a_closer_reupload():
    """The real case: an official video six seconds off the album length, beside
    a lyrics reupload five seconds off. Both are plainly the right track."""
    official = {"title": "Queen – Bohemian Rhapsody (Official Video)", "channel": "Queen Official", "duration": 360}
    reupload = {"title": "Queen - Bohemian Rhapsody (Lyrics In Italian)", "channel": "Queen Official", "duration": 359}

    best, score, _, _ = best_candidate("Queen", "Bohemian Rhapsody", 354, [reupload, official])

    assert best is official
    assert classify_confidence(score) == "high"


def test_a_tiebreak_never_crosses_a_confidence_band():
    """Preferring the official upload must not promote a worse match. A wrong
    track from the right channel is still the wrong track."""
    right_track = {"title": "Yellow", "channel": "Somber Sounds", "duration": 269}
    wrong_track = {"title": "Coldplay - Viva La Vida (Official Video)", "channel": "Coldplay", "duration": 242}

    best, _, _, _ = best_candidate("Coldplay", "Yellow", 269, [wrong_track, right_track])

    assert best is right_track


@pytest.mark.parametrize(
    "candidate",
    [
        {"title": "Yellow (Official Video)", "channel": "somebody"},
        {"title": "Yellow", "channel": "ColdplayVEVO"},
        {"title": "Yellow", "channel": "Coldplay - Topic"},
        {"title": "Yellow", "channel": "Queen Official"},
    ],
    ids=["official in title", "vevo", "topic channel", "official channel"],
)
def test_what_counts_as_the_artists_own_upload(candidate):
    assert is_official_source(candidate) is True


@pytest.mark.parametrize(
    "candidate",
    [
        {"title": "Yellow", "channel": "LyricLandia"},
        {"title": "Coldplay - Yellow (Lyrics)", "channel": "7clouds"},
        {"title": "Yellow", "channel": ""},
    ],
    ids=["third party", "lyrics reupload", "no channel"],
)
def test_what_does_not(candidate):
    assert is_official_source(candidate) is False


@pytest.mark.parametrize(
    "title",
    [
        "Coldplay - Yellow (Lyrics)",
        "Coldplay - Yellow (Letra)",
        "Coldplay - Yellow (Sub Español + Lyrics)",
        "Coldplay - Yellow (Traducida)",
        "Coldplay - Yellow (Subtitulado)",
    ],
)
def test_repackagings_come_after_a_plain_upload(title):
    repackaged = {"title": title, "channel": "Third Party", "duration": 269}
    plain = {"title": "Coldplay - Yellow", "channel": "Third Party", "duration": 269}

    best, _, _, _ = best_candidate("Coldplay", "Yellow", 269, [repackaged, plain])

    assert best is plain


def test_an_official_lyric_video_nets_out():
    """It is both things at once, and neither cancels the other's truth."""
    both = {"title": "Yellow (Official Lyric Video)", "channel": "Coldplay", "duration": 269}
    neither = {"title": "Yellow", "channel": "Coldplay", "duration": 269}

    with_both, _ = assess_candidate("Coldplay", "Yellow", 269, both)
    with_neither, _ = assess_candidate("Coldplay", "Yellow", 269, neither)

    assert with_both == pytest.approx(with_neither, abs=0.01)


def test_topic_audio_wins_over_an_official_music_video_for_the_same_song():
    video = {
        "title": "Yellow (Official Music Video)",
        "channel": "Coldplay",
        "duration": 269,
    }
    audio = {
        "title": "Yellow",
        "channel": "Coldplay - Topic",
        "duration": 269,
    }

    best, _, _, _ = best_candidate("Coldplay", "Yellow", 269, [video, audio])

    assert best is audio
