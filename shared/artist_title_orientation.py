"""Which half of a split video title is the artist.

A YouTube title carries no structure. "Artist - Song" is the convention, so the
left side is taken as the artist and that is a guess, not a reading. Uploaders
write "Song - Artist" often enough that the guess files real tracks under the
wrong name: "I Follow Rivers - Lykke Li" lands as *artist* "I Follow Rivers",
*title* "Lykke Li", and the song is then unfindable by either.

Position cannot settle it. A catalog can: ask what a real music database calls
this recording and see which orientation it agrees with. Soundsible already
talks to Deezer for discovery, so the lookup costs one cached request.

The decision is deliberately conservative. Reversing a pair is destructive —
it renames a song — so a reading counts as confirmed only when some catalog row
agrees with it on both names, and the pair is reversed only when the reversed
reading is confirmed and the positional one is not. Anything else keeps the
positional guess.

Duration is deliberately *not* consulted. Orientation is a question about
names, and every cut of a recording — radio edit, remix, live version, the
album master — shares its artist and its base title. Searching the song that
prompted this module returns five Lykke Li rows at 200s, 202s, 222s, 238s and
401s against a 284s upload; all five answer the orientation question
identically, and a duration window would reject every one of them.
"""

from __future__ import annotations

import logging
from dataclasses import dataclass
from typing import Any, Callable, Sequence

from shared.identification import Comparison, Scale, compare_words, level
from shared.text_utils import match_tokens, strip_brackets, strip_featuring

logger = logging.getLogger(__name__)

@dataclass(frozen=True)
class Orientation:
    artist: str
    title: str
    swapped: bool
    reason: str


def _row_artist(row: dict[str, Any]) -> str:
    """The artist name a Deezer row carries, however it nests it."""
    value = row.get("artist")
    if isinstance(value, dict):
        value = value.get("name")
    return str(value or "").strip()


def _words(text: object) -> tuple[str, ...]:
    """A name's words outside its brackets: "Lykke Li (La Vie d'Adèle)" is Lykke Li."""
    return match_tokens(strip_brackets(strip_featuring(text)))


# A catalog row confirms a reading when it names that artist and that title, word for word.
READING = Scale(level("confirmed", {"artist", "title"}))


def _confirms(artist: str, title: str, row: dict[str, Any]) -> bool:
    return READING.grade(Comparison("", {
        "artist": compare_words(_words(artist), _words(_row_artist(row))),
        "title": compare_words(_words(title), _words(row.get("title_short") or row.get("title") or "")),
    })) is not None


def choose_orientation(
    artist: str,
    title: str,
    rows: Sequence[dict[str, Any]],
) -> Orientation:
    """Pick the orientation a catalog agrees with. Pure — no network.

    `rows` are Deezer-shaped track rows. Each is asked whether it names the
    pair in either order, so a song whose catalog entries are all remixes and
    radio edits still answers it: they disagree about which cut this is and
    agree completely about whose song it is.

    The forward reading wins every tie, every ambiguity and every empty answer,
    because it is what the caller already believes.
    """
    forward = Orientation(artist, title, False, "positional")
    artist = (artist or "").strip()
    title = (title or "").strip()
    if not artist or not title:
        return forward

    rows = [row for row in rows if isinstance(row, dict)]
    if any(_confirms(artist, title, row) for row in rows):
        return forward
    winning_row = next((row for row in rows if _confirms(title, artist, row)), None)
    if winning_row is None:
        return forward

    # The side that becomes the artist is the one the uploader wrote *last*, so
    # it carries whatever context they appended: "Lykke Li (La Vie d'Adèle/La
    # Vida de Adele)" is a film reference, not a band. The catalog just told us
    # this artist's name, and it earned that by matching — so use it, and keep
    # our own title, which was the clean half all along.
    catalog_artist = _row_artist(winning_row) or title

    logger.info("Orientation: reading %r / %r as artist %r, title %r", artist, title, catalog_artist, artist)
    return Orientation(catalog_artist, artist, True, "catalog")


def resolve_orientation(
    artist: str,
    title: str,
    *,
    search: Callable[[str], Sequence[dict[str, Any]]] | None = None,
) -> Orientation:
    """`choose_orientation` with the Deezer lookup wired in.

    Never raises and never blocks acquisition: a provider that is down, slow or
    unhelpful leaves the positional reading exactly as it was.
    """
    artist = (artist or "").strip()
    title = (title or "").strip()
    if not artist or not title:
        return Orientation(artist, title, False, "positional")

    if search is None:
        def search(query: str) -> Sequence[dict[str, Any]]:
            from shared.providers import deezer

            return deezer.search_tracks(query, 5)

    # Normalised, because the raw pair is what a person typed into a video
    # title. "Lykke Li (La Vie d'Adèle/La Vida de Adele)" returns *nothing* from
    # Deezer — the parenthetical is context for the upload, not part of any
    # recording's name, and it makes the query match no catalog row at all.
    # Dropping brackets and punctuation leaves the shape a catalog can answer.
    query = " ".join((*_words(artist), *_words(title)))
    if not query:
        return Orientation(artist, title, False, "positional")

    try:
        # One query, both readings scored against its answers: the catalog does
        # not care which order the words arrived in, so asking twice would buy
        # nothing but a second round trip.
        rows = search(query) or []
    except Exception as exc:  # pragma: no cover — orientation is best-effort
        logger.debug("Orientation lookup failed for %r / %r: %s", artist, title, exc)
        return Orientation(artist, title, False, "lookup_failed")

    return choose_orientation(artist, title, rows)
