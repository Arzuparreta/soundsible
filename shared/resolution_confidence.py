"""Which YouTube upload is a recording.

A request names a recording: its artist, its title and, when known, its
running time (from Deezer, a library file, a playlist being imported). Each
candidate upload is compared with it dimension by dimension, and each
dimension agrees, conflicts or cannot tell (:mod:`shared.identification`):

``title``
    The words of the two titles, without version markers and featured
    credits. Agrees when one title holds every word of the other outside its
    brackets: ``Aida: Preludio`` is the request ``Verdi: Aida: Preludio``, and
    ``Space Oddity (2009 Remaster)`` the request ``Space Oddity (2015
    Remaster)``. Conflicts when the two share no word.
``artist``
    The names the upload credits: YouTube Music's structured artists, an
    ``Artist - Song`` title, the channel without its ``Topic``, ``VEVO`` or
    ``Official`` label. Conflicts only when the upload states another artist
    in its metadata or its title; a channel is who uploaded it, which is never
    a statement against the request (a Topic channel names the performer of a
    recording Deezer credits to its composer).
``duration``
    The two running times (:data:`UPLOAD`).
``version``
    Live, remix, karaoke, a cover…: a marker on one side only conflicts, so a
    request for the remix finds the remix and nobody gets the live take of a
    studio track.

The levels an upload can reach are :data:`UPLOAD_SCALE`, and the choice is
:func:`shared.identification.decide`: an upload that agrees on everything
another agrees on, and more, wins over it (an exact title over a "G-Mix" that
carries no version marker; the album's running time over a video's). Uploads
the decision cannot tell apart are one recording to the listener when their
level is high, so the one played is the most official of them
(``source_rank``), then one that is not a lyrics or translation repost.

The result keeps the shape every caller and stored resolution already has:
``confidence_reason`` names the level, and ``confidence`` is its value on the
0–1 scale (:data:`CONFIDENCE_HIGH`, :data:`CONFIDENCE_MEDIUM`) that stored
resolutions and clients read. Nothing is weighted: the number is the level.
"""

from __future__ import annotations

import re

from shared.identification import (
    Agreement,
    Comparison,
    Scale,
    decide,
    level,
    credit_segments,
    DurationTolerance,
    compare_duration,
    compare_words,
    folded_contains,
)
from shared.music_identity import (
    artist_name_words,
    canonical_music_identity,
    clean_artist,
    plain_words,
    song_title_words,
    version_markers,
    youtube_music_metadata,
)
from shared.text_utils import match_tokens, strip_featuring

CONFIDENCE_HIGH = 0.75
CONFIDENCE_MEDIUM = 0.40

#: Two uploads of one recording. A music video adds an intro or an outro of
#: tens of seconds and is still the recording; an extended mix or a radio edit
#: is another.
UPLOAD = DurationTolerance(agree_seconds=5, agree_ratio=0.02, conflict_seconds=30, conflict_ratio=0.15)

#: Words that make a recording a different thing from the track asked for,
#: compared both ways and word-bounded ("Alive" is not live).
#: Reposts of a recording by somebody else, with lyrics or a translation over it.
_REPACKAGE_RES = tuple(
    re.compile(rf"(?<!\w){re.escape(marker)}(?!\w)", re.IGNORECASE)
    for marker in (
        "lyrics", "lyric video", "letra", "letras", "sub espanol", "sub español",
        "subtitulado", "traducida", "traduccion", "traducción",
    )
)

_OFFICIAL_CHANNEL_MARKERS = ("vevo", "- topic", "official")

# What an upload is, surest first, each on the stored 0–1 scale.
UPLOAD_SCALE = Scale(
    level("title_artist_duration", {"title", "artist", "duration"}, value=1.0),
    # Without a running time, only the request's exact title names the recording.
    level("title_artist", {"title", "artist", "words"}, value=0.85),
    level("title_artist_unconfirmed", {"title", "artist"}, value=0.65),
    level("title_only", {"title"}, value=0.55),
    level("weak", {"artist"}, {"duration"}, value=0.3),
    # Another cut of the song usually runs another length: its running time
    # does not make it another song.
    level("other_version", {"title"}, tolerates={"version", "duration"}, value=0.2),
)
_NAME_SPLIT = re.compile(r"\s*(?:,|&|\+|/|\bx\b|\band\b|\by\b|\bfeat\.?|\bft\.?|\bwith\b|\bcon\b)\s*", re.IGNORECASE)


def _title_readings(title: str) -> list[frozenset[str]]:
    """The request's words, and the same without a leading credit (``Verdi: Aida: Preludio``)."""
    readings = [song_title_words(title)[1]]
    segments = credit_segments(strip_featuring(title))
    if len(segments) > 1 and len(match_tokens(segments[0])) <= 3:
        readings.append(song_title_words(" ".join(segments[1:]))[1])
    return readings


def _compare_title(title: str, artist: str, candidate: dict) -> dict[str, Agreement]:
    """``title``: one title holds the other's words outside its brackets.
    ``words``: past its artist's name and its presentation labels, the upload's
    title says exactly the request's words, brackets included."""
    sought_core, sought = song_title_words(title)
    found_core, found = song_title_words(str(candidate.get("title") or ""))
    if not sought or not found:
        return {"title": Agreement.UNKNOWN}
    # The upload's own title must say more than one word to stand for a longer request.
    if sought_core <= found or (len(found_core) > 1 and found_core <= sought):
        names = frozenset(match_tokens(artist)) | frozenset(
            t for name in _credits(candidate)[0] + _credits(candidate)[1] for t in match_tokens(name)
        )
        plain_found = plain_words(found - (names - sought))
        exact = any(plain_words(words) == plain_found for words in _title_readings(title))
        return {"title": Agreement.AGREE, **({"words": Agreement.AGREE} if exact else {})}
    return {"title": Agreement.UNKNOWN if sought & found else Agreement.CONFLICT}


def _credits(candidate: dict) -> tuple[list[str], list[str]]:
    """Names the upload states about its music, and the name of its channel."""
    meta = youtube_music_metadata(candidate)
    channel = clean_artist(candidate.get("channel") or candidate.get("uploader") or "")
    if meta.get("artist_metadata_explicit"):
        stated = [str(a) for a in (meta.get("artists") or []) if a] or [str(meta.get("artist") or "")]
    else:
        # An "Artist - Song" title; a name that is only the channel's says nothing.
        artist = str(meta.get("artist") or "")
        stated = [artist] if artist and match_tokens(artist) != match_tokens(channel) else []
    return [s for s in stated if s], [channel] if channel else []


def _names_in(tokens: tuple[str, ...], name: tuple[str, ...]) -> bool:
    """``name`` written in ``tokens``, word for word or run together (``Kase.O`` in ``KaseO TV``)."""
    if not name:
        return False
    if folded_contains(tokens, name):
        return True
    compact = "".join(name)
    return any(
        "".join(tokens[i:j]) == compact for i in range(len(tokens)) for j in range(i + 1, len(tokens) + 1)
    )


def _compare_artist(artist: str, candidate: dict) -> Agreement:
    sought = match_tokens(artist)
    if not sought:
        return Agreement.UNKNOWN
    # Each credited name of the request on its own: "Massive Attack, Elizabeth Fraser".
    sought_names = [t for part in _NAME_SPLIT.split(artist) if (t := match_tokens(part))]
    stated, channel = _credits(candidate)
    for name in (*stated, *channel):
        tokens = match_tokens(name)
        if _names_in(tokens, sought) or any(
            _names_in(tokens, part) or tokens == part for part in sought_names if len("".join(part)) >= 4
        ):
            return Agreement.AGREE
    compact = "".join(sought)
    for name in channel:
        # A channel named after the artist with something run onto it: "RealVIXX", "LuzbelOficialMexico".
        joined = "".join(match_tokens(name))
        if len(compact) >= 4 and joined != compact and (joined.startswith(compact) or joined.endswith(compact)):
            return Agreement.AGREE
    if _names_in(match_tokens(candidate.get("title")), sought):
        # "Yellow - Coldplay": the artist is in the title, on whichever side.
        return Agreement.AGREE
    if stated and all(compare_words(artist_name_words(name), artist_name_words(artist)) is Agreement.CONFLICT for name in stated):
        return Agreement.CONFLICT
    return Agreement.UNKNOWN


def compare_candidate(artist: str, title: str, duration_s: int | float | None, candidate: dict) -> dict[str, Agreement]:
    """One upload against the recording asked for, dimension by dimension."""
    candidate_title = str(candidate.get("title") or "")
    dims: dict[str, Agreement] = {}
    if candidate_title:
        dims.update(_compare_title(title, artist, candidate))
        if version_markers(candidate_title) != version_markers(title):
            dims["version"] = Agreement.CONFLICT
    dims["artist"] = _compare_artist(artist, candidate)
    dims["duration"] = compare_duration(candidate.get("duration"), duration_s, UPLOAD)
    return dims


def assess_candidate(artist: str, title: str, duration_s: int | float | None, candidate: dict) -> tuple[float, str]:
    """One upload's level on its own, as (stored value, name)."""
    found = UPLOAD_SCALE.grade(Comparison("", compare_candidate(artist, title, duration_s, candidate)))
    return (found.value, found.name) if found else (0.0, "no_match")


def classify_confidence(score: float) -> str:
    if score >= CONFIDENCE_HIGH:
        return "high"
    if score >= CONFIDENCE_MEDIUM:
        return "medium"
    return "low"


def is_official_source(candidate: dict) -> bool:
    """True when a candidate looks like the artist's own upload: these are the
    uploads still there next year, when a repost has been taken down."""
    title = candidate.get("title") or ""
    channel = (candidate.get("channel") or candidate.get("uploader") or "").casefold()
    if any(marker in channel for marker in _OFFICIAL_CHANNEL_MARKERS):
        return True
    return bool(re.search(r"(?<!\w)official(?!\w)", title, re.IGNORECASE))


def _source_rank(artist: str, candidate: dict) -> int:
    channel = candidate.get("channel") or candidate.get("uploader") or ""
    return canonical_music_identity(artist, candidate.get("title") or "", channel=channel).source_rank


def _repackaged(candidate: dict) -> bool:
    return any(pattern.search(candidate.get("title") or "") for pattern in _REPACKAGE_RES)


def best_candidate(
    artist: str,
    title: str,
    duration_s: int | float | None,
    candidates: list[dict],
    top_n: int = 5,
) -> tuple[dict | None, float, str, list[dict]]:
    """The upload to play for a recording, with the alternatives in order.

    Returns ``(best, confidence, confidence_reason, ranked)``; each ranked
    candidate carries its own ``confidence``, ``confidence_reason`` and
    ``confidence_level``, capped at ``top_n``.
    """
    if not candidates:
        return None, 0.0, "no_match", []
    comparisons = [
        Comparison(str(index), compare_candidate(artist, title, duration_s, candidate))
        for index, candidate in enumerate(candidates)
    ]

    def preference(c: Comparison) -> tuple:
        # Every level the listener is told is high names this recording, so
        # those uploads are interchangeable: play the artist's own, then one
        # that is not a repost. Below that each level is a guess, surer first.
        candidate = candidates[int(c.candidate_id)]
        found = UPLOAD_SCALE.grade(c)
        tier = 0 if found and found.value >= CONFIDENCE_HIGH else UPLOAD_SCALE.rank(found)
        return (tier, -_source_rank(artist, candidate), _repackaged(candidate), UPLOAD_SCALE.rank(found), int(c.candidate_id))

    verdict = decide(comparisons, UPLOAD_SCALE, same_entity=lambda a, b: True, representative=preference)
    ordered = sorted(comparisons, key=preference)
    if verdict.resolved:
        ordered.remove(next(c for c in ordered if c.candidate_id == verdict.entity_id))
        ordered.insert(0, next(c for c in comparisons if c.candidate_id == verdict.entity_id))

    def described(c: Comparison) -> dict:
        found = UPLOAD_SCALE.grade(c)
        value, reason = (found.value, found.name) if found else (0.0, "no_match")
        return {
            **candidates[int(c.candidate_id)],
            "confidence": value, "confidence_reason": reason, "confidence_level": classify_confidence(value),
        }

    ranked = [described(c) for c in ordered[:top_n]]
    best = ranked[0]
    return candidates[int(ordered[0].candidate_id)], best["confidence"], best["confidence_reason"], ranked


def rerank_cached_resolution(
    artist: str,
    title: str,
    duration_s: int | float | None,
    cached: dict,
) -> dict | None:
    """The cached resolution decided again for a running time, if that changes it.

    The cache is keyed by artist and title alone, so whoever resolves a song
    first decides it for everyone after, and a caller that knew no running
    time lets a music video beat the album audio. A later caller that knows
    the time decides again among the candidates already stored, with no
    search. Returns the record to store in place of ``cached``, or None when
    nothing changes. A winner the stored candidates do not include was chosen
    some other way (by a person, say) and is left alone.
    """
    candidates = cached.get("candidates") or []
    winner = cached.get("id")
    if not duration_s or not winner or not any(c.get("id") == winner for c in candidates):
        return None
    best, score, reason, ranked = best_candidate(artist, title, duration_s, candidates)
    if not best:
        return None
    try:
        same_score = abs(float(cached.get("confidence")) - score) < 0.001
    except (TypeError, ValueError):
        same_score = False
    if best.get("id") == winner and same_score and cached.get("confidence_reason") == reason:
        return None
    best_id = best.get("id", "")
    return {
        "id": best_id,
        "duration": best.get("duration"),
        "thumbnail": best.get("thumbnail") or f"https://img.youtube.com/vi/{best_id}/mqdefault.jpg",
        "webpage_url": best.get("webpage_url") or f"https://www.youtube.com/watch?v={best_id}",
        "channel": best.get("channel") or best.get("uploader") or "",
        "confidence": score,
        "confidence_reason": reason,
        "candidates": ranked,
    }
