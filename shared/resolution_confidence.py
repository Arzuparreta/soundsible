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

Every upload with no conflict that agrees on title and artist, and either on
the running time or on the exact title (``words``: the upload's song title is
the request's, word for word), is this recording. Such uploads are
interchangeable as far as identity goes, so the one played is the most
official of them (``source_rank``), then one that is not a lyrics or
translation repost, then one whose running time agrees. An upload that only
holds the title and the artist, or only the title, is a guess to confirm.

The result keeps the shape every caller and stored resolution already has:
``confidence_reason`` names the category, and ``confidence`` writes it on the
0–1 scale (:data:`CONFIDENCE_HIGH`, :data:`CONFIDENCE_MEDIUM`) that stored
resolutions and clients read. Nothing is weighted: the number is the category.
"""

from __future__ import annotations

import re

from shared.identification import (
    Agreement,
    credit_segments,
    DurationTolerance,
    compare_duration,
    compare_words,
    folded_contains,
)
from shared.music_identity import PRESENTATION_TOKENS, canonical_music_identity, clean_artist, youtube_music_metadata
from shared.text_utils import match_tokens, strip_featuring

CONFIDENCE_HIGH = 0.75
CONFIDENCE_MEDIUM = 0.40

#: Two uploads of one recording. A music video adds an intro or an outro of
#: tens of seconds and is still the recording; an extended mix or a radio edit
#: is another.
UPLOAD = DurationTolerance(agree_seconds=5, agree_ratio=0.02, conflict_seconds=30, conflict_ratio=0.15)

#: Words that make a recording a different thing from the track asked for,
#: compared both ways and word-bounded ("Alive" is not live).
_VERSION_MARKERS = (
    "live",
    "cover",
    "karaoke",
    "instrumental",
    "remix",
    "acoustic",
    "unplugged",
    "sped up",
    "slowed",
    "nightcore",
    "8d",
    "reverb",
    "tribute",
    "medley",
    "mashup",
    "parody",
    "backing track",
    "acapella",
    "extended",
    "radio edit",
    "club mix",
    "vip mix",
    "demo",
    "trailer",
    "teaser",
    "snippet",
    "preview",
)
_MARKER_ALIASES = {
    "live": ("live", "en directo", "en vivo", "directo"),
    "acapella": ("acapella", "a cappella", "a capela"),
}
_MARKER_RES = {
    marker: re.compile(
        r"(?<!\w)(?:" + "|".join(re.escape(word) for word in _MARKER_ALIASES.get(marker, (marker,))) + r")(?!\w)",
        re.IGNORECASE,
    )
    for marker in _VERSION_MARKERS
}
_MARKER_WORDS = frozenset(
    token for marker in _VERSION_MARKERS for word in _MARKER_ALIASES.get(marker, (marker,)) for token in match_tokens(word)
)

#: Reposts of a recording by somebody else, with lyrics or a translation over it.
_REPACKAGE_RES = tuple(
    re.compile(rf"(?<!\w){re.escape(marker)}(?!\w)", re.IGNORECASE)
    for marker in (
        "lyrics", "lyric video", "letra", "letras", "sub espanol", "sub español",
        "subtitulado", "traducida", "traduccion", "traducción",
    )
)

_OFFICIAL_CHANNEL_MARKERS = ("vevo", "- topic", "official")
# Words too common in band names to say two artists are different ones.
_NAME_FILLER = frozenset({"the", "and", "los", "las", "les", "die", "der", "el", "la", "le", "de", "y"})

# Category → (rank, number on the stored scale). Lower ranks are better answers.
_CATEGORIES = {
    "title_artist_duration": (0, 1.0),
    "title_artist": (0, 0.85),
    "title_artist_unconfirmed": (1, 0.65),
    "title_only": (2, 0.55),
    "weak": (3, 0.3),
    "other_version": (4, 0.2),
    "no_match": (5, 0.0),
}
_NAME_SPLIT = re.compile(r"\s*(?:,|&|\+|/|\bx\b|\band\b|\by\b|\bfeat\.?|\bft\.?|\bwith\b|\bcon\b)\s*", re.IGNORECASE)


def _versions(text: str) -> frozenset[str]:
    return frozenset(marker for marker, pattern in _MARKER_RES.items() if pattern.search(text or ""))


_BRACKETS = re.compile(r"\s*[\(\[][^\)\]]*[\)\]]")
# Words an upload adds around a song's title that do not make it another
# recording: how it is presented, and a remaster of the same master.
_NEUTRAL_WORDS = PRESENTATION_TOKENS | frozenset({
    "mv", "visual", "visualizer", "visualiser", "officiel", "remaster", "remastered", "remasterizado",
    "remasterizada", "quality", "high", "version", "versión", "ost",
})


def _plain(words: frozenset[str]) -> frozenset[str]:
    return frozenset(w for w in words if w not in _NEUTRAL_WORDS and not w.isdigit())


def _title_words(text: str) -> tuple[frozenset[str], frozenset[str]]:
    """The words of a title outside its brackets, and all of them."""
    clean = strip_featuring(text)
    every = frozenset(t for t in match_tokens(clean) if t not in _MARKER_WORDS)
    core = frozenset(t for t in match_tokens(_BRACKETS.sub(" ", clean)) if t not in _MARKER_WORDS)
    return core or every, every


def _title_readings(title: str) -> list[frozenset[str]]:
    """The request's words, and the same without a leading credit (``Verdi: Aida: Preludio``)."""
    readings = [_title_words(title)[1]]
    segments = credit_segments(strip_featuring(title))
    if len(segments) > 1 and len(match_tokens(segments[0])) <= 3:
        readings.append(_title_words(" ".join(segments[1:]))[1])
    return readings


def _compare_title(title: str, artist: str, candidate: dict) -> dict[str, Agreement]:
    """``title``: one title holds the other's words outside its brackets.
    ``words``: past its artist's name and its presentation labels, the upload's
    title says exactly the request's words, brackets included."""
    sought_core, sought = _title_words(title)
    found_core, found = _title_words(str(candidate.get("title") or ""))
    if not sought or not found:
        return {"title": Agreement.UNKNOWN}
    # The upload's own title must say more than one word to stand for a longer request.
    if sought_core <= found or (len(found_core) > 1 and found_core <= sought):
        names = frozenset(match_tokens(artist)) | frozenset(
            t for name in _credits(candidate)[0] + _credits(candidate)[1] for t in match_tokens(name)
        )
        plain_found = _plain(found - (names - sought))
        exact = any(_plain(words) == plain_found for words in _title_readings(title))
        return {"title": Agreement.AGREE, **({"words": Agreement.AGREE} if exact else {})}
    return {"title": Agreement.UNKNOWN if sought & found else Agreement.CONFLICT}


def _artist_words(name: str) -> frozenset[str]:
    return frozenset(t for t in match_tokens(name) if len(t) > 1 and t not in _NAME_FILLER)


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
    if stated and all(compare_words(_artist_words(name), _artist_words(artist)) is Agreement.CONFLICT for name in stated):
        return Agreement.CONFLICT
    return Agreement.UNKNOWN


def compare_candidate(artist: str, title: str, duration_s: int | float | None, candidate: dict) -> dict[str, Agreement]:
    """One upload against the recording asked for, dimension by dimension."""
    candidate_title = str(candidate.get("title") or "")
    dims: dict[str, Agreement] = {}
    if candidate_title:
        dims.update(_compare_title(title, artist, candidate))
        if _versions(candidate_title) != _versions(title):
            dims["version"] = Agreement.CONFLICT
    dims["artist"] = _compare_artist(artist, candidate)
    dims["duration"] = compare_duration(candidate.get("duration"), duration_s, UPLOAD)
    return dims


def category(dims: dict[str, Agreement]) -> str:
    conflicts = {k for k, v in dims.items() if v is Agreement.CONFLICT}
    agreed = {k for k, v in dims.items() if v is Agreement.AGREE}
    if conflicts:
        # Another cut of the song usually runs another length: its running time
        # does not make it another song.
        if "version" in conflicts and conflicts <= {"version", "duration"} and "title" in agreed:
            return "other_version"
        return "no_match"
    if {"title", "artist", "duration"} <= agreed:
        return "title_artist_duration"
    if {"title", "artist"} <= agreed:
        # Without a running time, only the request's exact title names the recording.
        return "title_artist" if "words" in agreed else "title_artist_unconfirmed"
    if "title" in agreed:
        return "title_only"
    return "weak" if agreed else "no_match"


def assess_candidate(artist: str, title: str, duration_s: int | float | None, candidate: dict) -> tuple[float, str]:
    """One upload's category, and that category on the stored 0–1 scale."""
    reason = category(compare_candidate(artist, title, duration_s, candidate))
    return _CATEGORIES[reason][1], reason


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
    assessed = []
    for index, candidate in enumerate(candidates):
        dims = compare_candidate(artist, title, duration_s, candidate)
        reason = category(dims)
        rank, score = _CATEGORIES[reason]
        assessed.append((
            (
                rank,
                -_source_rank(artist, candidate),
                _repackaged(candidate),
                dims.get("duration") is not Agreement.AGREE,
                index,
            ),
            score,
            reason,
            candidate,
        ))
    assessed.sort(key=lambda item: item[0])
    _, best_score, best_reason, best = assessed[0]
    ranked = [
        {**c, "confidence": s, "confidence_reason": r, "confidence_level": classify_confidence(s)}
        for _, s, r, c in assessed[:top_n]
    ]
    return best, best_score, best_reason, ranked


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
