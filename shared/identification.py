"""Which catalogue entity an observation of music refers to.

Shared by every product that has to recognise music it did not catalogue
itself: a track in the listener's library, a row a provider returned, an
upload. Each product supplies what it compares (Soundsible Classic compares a
work's composer, catalogue number, ordinal, form, key, nickname and title);
this module supplies the parts that do not depend on what is compared:

* :class:`Observation` — what one source says about a piece of music, with the
  credited names kept apart from whoever uploaded it;
* :func:`credit_segments` and :class:`NameIndex` — which known people a text or
  a credit field names;
* comparers that answer agree, conflict or cannot tell for one dimension
  (:func:`compare_ids`, :func:`compare_sets`, :func:`compare_words`,
  :func:`compare_credits`, :func:`compare_duration`, and :func:`compare_all`
  for several of one kind);
* :class:`Scale` — the answers one kind of decision can give, surest first,
  each a :class:`Level` naming the agreements that earn it and the conflicts
  that only lower a candidate to it;
* :func:`decide` — the decision itself, and :func:`assign`, which pairs two
  lists (the tracks of a release and the uploads of an album) one to one.

Every place Soundsible or Classic recognises music declares its dimensions and
its scale and calls :func:`decide` (or :meth:`Scale.grade` when it only asks
whether one candidate is enough). None of them carries a decision of its own.

The decision asks "which entity is this?" against every candidate the
observation could be, never "is this compatible with X?" against one entity on
its own. Each candidate is compared dimension by dimension, and each dimension
agrees, conflicts or cannot tell (:class:`Agreement`), as
:func:`shared.music_identity.recordings_conflict` already does for recording
IDs. A candidate with a conflict is out. Of the rest, the observation is the
one candidate whose agreements no other candidate's agreements contain; when
several remain, it is ambiguous. Nothing is weighted: a title shared by thirty
works identifies none of them because thirty candidates remain, not because a
score fell below a threshold.
"""

from __future__ import annotations

import re
from collections.abc import Callable, Iterable, Mapping
from dataclasses import dataclass, field
from enum import Enum
from typing import Any, Optional

from shared.text_utils import collapse_text, match_tokens


class Agreement(Enum):
    AGREE = "agree"
    CONFLICT = "conflict"
    UNKNOWN = "unknown"


def compare_sets(observed: Iterable[Any], expected: Iterable[Any]) -> Agreement:
    """AGREE when the two share a value, CONFLICT when both are known and share none."""
    left, right = set(observed), set(expected)
    if not left or not right:
        return Agreement.UNKNOWN
    return Agreement.AGREE if left & right else Agreement.CONFLICT


def compare_ids(left: Mapping[str, str], right: Mapping[str, str], priority: Iterable[str]) -> Agreement:
    """The first identifier both sides carry decides: the same value agrees, another conflicts.

    Two portable IDs of one recording (ISRC, MusicBrainz) can corroborate
    different provider entries; when both carry the most trusted one, it alone
    decides.
    """
    for name in priority:
        if name in left and name in right:
            return Agreement.AGREE if left[name] == right[name] else Agreement.CONFLICT
    return Agreement.UNKNOWN


def compare_words(observed: Iterable[str], expected: Iterable[str], *, contained_agrees: bool = False) -> Agreement:
    """Two names written as words: the same words agree, no shared word conflicts.

    With ``contained_agrees``, an observation that holds every word of the
    expected name also agrees (an upload titled ``Yellow (Remastered 2011)``
    names the song ``Yellow``). Anything between cannot tell.
    """
    left, right = set(observed), set(expected)
    if not left or not right:
        return Agreement.UNKNOWN
    if left == right or (contained_agrees and right <= left):
        return Agreement.AGREE
    return Agreement.UNKNOWN if left & right else Agreement.CONFLICT


def compare_credits(observed: Iterable[str], expected: Iterable[str]) -> Agreement:
    """Two credits written as words, either of which may list more names.

    ``Juice WRLD, Marshmello`` credits ``Juice WRLD``, and ``Shakira, Burna
    Boy`` is credited by ``Shakira``: one holding every word of the other
    agrees; no word in common conflicts.
    """
    left, right = set(observed), set(expected)
    if left and right and (left <= right or right <= left):
        return Agreement.AGREE
    return compare_words(left, right)


def compare_all(agreements: Iterable[Agreement]) -> Agreement:
    """Several comparisons of one dimension (each movement's running time) as one.

    Any conflict conflicts; every one agreeing agrees; otherwise, or with
    nothing compared, it cannot tell.
    """
    found = set(agreements)
    if Agreement.CONFLICT in found:
        return Agreement.CONFLICT
    return Agreement.AGREE if found == {Agreement.AGREE} else Agreement.UNKNOWN


@dataclass(frozen=True)
class DurationTolerance:
    """How far apart two running times of one thing can be, and how far two things are.

    Within ``max(agree_seconds, agree_ratio × longer)`` they agree; beyond
    ``max(conflict_seconds, conflict_ratio × longer)`` they conflict; between
    the two the running times cannot tell.
    """

    agree_seconds: float
    agree_ratio: float
    conflict_seconds: float
    conflict_ratio: float


#: One audio from two sources, such as a release's track and the same track on
#: another service: masters differ by a few seconds of silence and fades, a
#: different performance or edit by more.
SAME_AUDIO = DurationTolerance(agree_seconds=4, agree_ratio=0.025, conflict_seconds=10, conflict_ratio=0.06)


def compare_duration(observed: Any, expected: Any, tolerance: DurationTolerance) -> Agreement:
    left, right = _int_or_none(observed), _int_or_none(expected)
    if not left or not right:
        return Agreement.UNKNOWN
    delta, longer = abs(left - right), max(left, right)
    if delta <= max(tolerance.agree_seconds, tolerance.agree_ratio * longer):
        return Agreement.AGREE
    if delta > max(tolerance.conflict_seconds, tolerance.conflict_ratio * longer):
        return Agreement.CONFLICT
    return Agreement.UNKNOWN


@dataclass(frozen=True)
class Comparison:
    """One candidate compared with one observation, dimension by dimension."""

    candidate_id: str
    dimensions: Mapping[str, Agreement]

    @property
    def agreed(self) -> frozenset[str]:
        return frozenset(k for k, v in self.dimensions.items() if v is Agreement.AGREE)

    @property
    def conflicts(self) -> frozenset[str]:
        return frozenset(k for k, v in self.dimensions.items() if v is Agreement.CONFLICT)


RESOLVED = "resolved"
AMBIGUOUS = "ambiguous"
UNRESOLVED = "unresolved"


@dataclass(frozen=True)
class Level:
    """One answer a decision can give, and what a candidate needs to earn it.

    ``needs`` lists sets of dimensions; a candidate earns the level when every
    dimension of one of those sets agrees. ``tolerates`` names the dimensions
    whose conflict lowers a candidate to this level instead of ruling it out:
    another album does not make a library track another song, it only means
    asking first. ``value`` is the level on the 0–1 scale callers store.
    """

    name: str
    needs: tuple[frozenset[str], ...]
    tolerates: frozenset[str] = frozenset()
    value: float = 1.0

    def reached_by(self, comparison: "Comparison") -> bool:
        return comparison.conflicts <= self.tolerates and any(need <= comparison.agreed for need in self.needs)


def level(name: str, *needs: Iterable[str], tolerates: Iterable[str] = (), value: float = 1.0) -> Level:
    """``level("same", {"title", "artist"}, {"isrc"})``: either set earns it."""
    return Level(name, tuple(frozenset(n) for n in needs), frozenset(tolerates), value)


@dataclass(frozen=True)
class Scale:
    """The levels one kind of decision can give, surest first."""

    levels: tuple[Level, ...]

    def __init__(self, *levels: Level):
        object.__setattr__(self, "levels", tuple(levels))

    def grade(self, comparison: Comparison) -> Optional[Level]:
        """The surest level the candidate earns on its own, or None."""
        return next((lvl for lvl in self.levels if lvl.reached_by(comparison)), None)

    def rank(self, found: Optional[Level]) -> int:
        """Position of a level, surest first; a candidate with none comes last."""
        return self.levels.index(found) if found is not None else len(self.levels)

    def by_name(self, name: str) -> Level:
        return next(lvl for lvl in self.levels if lvl.name == name)


@dataclass(frozen=True)
class Verdict:
    status: str
    entity_id: Optional[str]
    agreed: frozenset[str]
    # Candidates still possible: the chosen one, or the ones it could not be told from.
    front: tuple[str, ...]
    considered: int
    reason: str
    level: Optional[Level] = None

    @property
    def resolved(self) -> bool:
        return self.status == RESOLVED

    @property
    def value(self) -> float:
        return self.level.value if self.level is not None and self.resolved else 0.0


def decide(
    comparisons: Iterable[Comparison],
    scale: Scale,
    *,
    same_entity: Optional[Callable[[Comparison, Comparison], bool]] = None,
    representative: Optional[Callable[[Comparison], Any]] = None,
) -> Verdict:
    """The entity an observation is, at the surest level it can be named, or why not.

    The surest level any candidate earns sets the bar. Every candidate whose
    conflicts that level tolerates still contends, whether or not it earns the
    level itself: a candidate that agrees on as much in other ways keeps the
    observation ambiguous. Of the contenders, the observation is the one whose
    agreements no other contender's contain. ``same_entity`` recognises two
    candidates that are one entity for this question (two catalogue rows of one
    work, two uploads of one recording); ``representative`` orders them, lowest
    first, to pick the one to answer with.
    """
    rows = list(comparisons)
    earned = [found for found in map(scale.grade, rows) if found is not None]
    bar = min(earned, key=scale.rank) if earned else None
    tolerated = bar.tolerates if bar is not None else frozenset()
    contenders = [c for c in rows if c.agreed and c.conflicts <= tolerated]
    if not contenders:
        return Verdict(UNRESOLVED, None, frozenset(), (), len(rows), "no_candidate_agrees")
    front = [c for c in contenders if not any(other.agreed > c.agreed for other in contenders)]
    if len(front) > 1 and same_entity is not None and all(same_entity(front[0], c) for c in front[1:]):
        front = [min(front, key=representative) if representative else front[0]]
    if len(front) > 1:
        return Verdict(
            AMBIGUOUS, None, frozenset(), tuple(c.candidate_id for c in front), len(rows),
            "several_candidates_fit_equally",
        )
    chosen = front[0]
    found = scale.grade(chosen)
    if found is None:
        return Verdict(
            UNRESOLVED, None, chosen.agreed, (chosen.candidate_id,), len(rows), "not_enough_to_name_one",
        )
    return Verdict(RESOLVED, chosen.candidate_id, chosen.agreed, (chosen.candidate_id,), len(rows), "unique", found)


def assign(
    rows: int,
    columns: int,
    compare: Callable[[int, int], Mapping[str, Agreement]],
    scale: Scale,
) -> dict[int, tuple[int, Verdict]]:
    """Pairs each row with the one column it is, at most one row per column.

    Each row is decided among the columns still free (:func:`decide`). A column
    two rows both decide on goes to neither; a column one row takes is no
    longer a candidate for the others, which are decided again. Rows that end
    without a column are left out: a release track with no upload that is
    it stays missing instead of borrowing a neighbour's.
    """
    table = {r: {c: Comparison(str(c), compare(r, c)) for c in range(columns)} for r in range(rows)}
    taken: dict[int, tuple[int, Verdict]] = {}
    while True:
        used = {col for col, _ in taken.values()}
        claims: dict[int, list[tuple[int, Verdict]]] = {}
        for r in range(rows):
            if r in taken:
                continue
            verdict = decide([cmp for c, cmp in table[r].items() if c not in used], scale)
            if verdict.resolved:
                claims.setdefault(int(verdict.entity_id or 0), []).append((r, verdict))
        settled = {col: found[0] for col, found in claims.items() if len(found) == 1}
        if not settled:
            return taken
        for col, (r, verdict) in settled.items():
            taken[r] = (col, verdict)


# ---------------------------------------------------------------------------
# Observations
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class Observation:
    """What one source says about one piece of music.

    ``artists`` and ``contributors`` are musical credits: names a provider or a
    tag file credits on the track and on its release. ``uploader`` is who
    published the file and is never evidence of who wrote or played the music.
    """

    title: str = ""
    album_title: str = ""
    artists: tuple[str, ...] = ()
    contributors: tuple[str, ...] = ()
    composer: str = ""
    work: str = ""
    movement: str = ""
    movement_number: Optional[int] = None
    track_number: Optional[int] = None
    disc_number: Optional[int] = None
    duration: Optional[int] = None
    work_mbid: str = ""
    isrc: str = ""
    uploader: str = ""
    source_id: str = ""


def _names(*values: Any) -> tuple[str, ...]:
    out: list[str] = []
    for value in values:
        text = collapse_text(value)
        if text and text not in out:
            out.append(text)
    return tuple(out)


def _int_or_none(value: Any) -> Optional[int]:
    try:
        number = int(value)
    except (TypeError, ValueError):
        return None
    return number if number > 0 else None


def observation_from_track(track: Any, tags: Optional[Mapping[str, Any]] = None) -> Observation:
    """A library track, with the tags of its file when it has one."""
    tags = tags or {}
    return Observation(
        title=collapse_text(getattr(track, "title", "")),
        album_title=collapse_text(getattr(track, "album", "")),
        artists=_names(getattr(track, "artist", ""), getattr(track, "album_artist", "")),
        composer=collapse_text(tags.get("composer")),
        work=collapse_text(tags.get("work")),
        movement=collapse_text(tags.get("movement_name")),
        movement_number=_int_or_none(tags.get("movement_number")),
        track_number=_int_or_none(getattr(track, "track_number", None)),
        disc_number=_int_or_none(getattr(track, "disc_number", None)),
        duration=_int_or_none(getattr(track, "duration", None)),
        work_mbid=collapse_text(tags.get("work_mbid")),
        isrc=collapse_text(getattr(track, "isrc", "")),
        source_id=str(getattr(track, "id", "") or ""),
    )


def observation_from_deezer(row: Mapping[str, Any], album: Optional[Mapping[str, Any]] = None) -> Observation:
    """A Deezer track row, with its album's credits when the album was read."""
    album_ref = row.get("album") if isinstance(row.get("album"), Mapping) else {}
    album = album or {}
    artist = row.get("artist")
    artist_name = artist.get("name") if isinstance(artist, Mapping) else artist
    album_artist = album.get("artist")
    album_artist_name = album_artist.get("name") if isinstance(album_artist, Mapping) else album_artist
    credits = [
        c.get("name") if isinstance(c, Mapping) else c
        for c in (*(row.get("contributors") or []), *(album.get("contributors") or []))
    ]
    return Observation(
        title=collapse_text(row.get("title")),
        album_title=collapse_text(album.get("title") or album_ref.get("title") or row.get("album_title")),
        artists=_names(artist_name, row.get("artist_name")),
        contributors=_names(album_artist_name, *credits),
        track_number=_int_or_none(row.get("track_position")),
        disc_number=_int_or_none(row.get("disk_number")),
        duration=_int_or_none(row.get("duration")),
        isrc=collapse_text(row.get("isrc")).upper(),
        source_id=str(row.get("id") or ""),
    )


# ---------------------------------------------------------------------------
# Credits written into titles
# ---------------------------------------------------------------------------

# "Composer: Work: Movement", "Composer - Work", "Work | Performer", "A // B".
# A colon must be followed by a space so "Hob. VIIe:1" and "Op. 27/2" stay whole.
_SEGMENT_SPLIT_RE = re.compile(r"\s*:\s+|\s*:$|\s+[-–—|/]{1,2}\s+|\s*//\s*|\s*\|\s*")


def credit_segments(text: Any) -> list[str]:
    """The parts of a credit-style title, in order: ``A: B - C`` is ``[A, B, C]``."""
    raw = collapse_text(text)
    if not raw:
        return []
    return [seg.strip(" \"'“”‘’") for seg in _SEGMENT_SPLIT_RE.split(raw) if seg and seg.strip(" \"'“”‘’")]


# ---------------------------------------------------------------------------
# Names of people
# ---------------------------------------------------------------------------

_PARTICLES = frozenset({"von", "van", "de", "del", "della", "da", "di", "du", "le", "la", "des", "d", "der", "den", "y"})
_SUFFIXES = frozenset({"jr", "sr", "junior", "senior", "ii", "iii"})
_TRANSLITERATION = (
    ("tsch", "ch"), ("tch", "ch"), ("sch", "sh"), ("kh", "ch"), ("ph", "f"),
    ("w", "v"), ("y", "i"), ("j", "i"), ("ou", "u"), ("ck", "k"),
)


def name_key(token: str) -> str:
    """One folded name token with its transliteration variants made equal.

    Rachmaninoff, Rachmaninov and Rachmaninow, or Tchaikovsky and Tschaikowsky,
    are one name written through different languages. Only used after an exact
    spelling has failed, so two catalogue names that the key would merge
    (Schumann and Schuman) are still told apart when written exactly.
    """
    key = token
    for old, new in _TRANSLITERATION:
        key = key.replace(old, new)
    key = re.sub(r"(.)\1+", r"\1", key)
    if len(key) > 3 and key.endswith("f"):
        key = key[:-1] + "v"
    return key


def _initials(tokens: Iterable[str]) -> str:
    return "".join(t[0] for t in tokens if t and t not in _PARTICLES)


@dataclass(frozen=True)
class Person:
    id: str
    name: str
    short_name: str = ""
    aliases: tuple[str, ...] = ()


@dataclass
class _Entry:
    surnames: list[tuple[str, ...]] = field(default_factory=list)
    initials: str = ""


class NameIndex:
    """Known people, and which of them a text or a credit field names.

    A full name (``Dmitri Shostakovich``, any alias) names its person anywhere
    in a text. A surname alone names everyone with that surname (``Bach``), and
    only when it is the whole of a credit or of a title segment, opens a title
    segment as a possessive (``Beethoven's``), or carries initials
    (``J.S. Bach``, ``Bach, JS``). A surname with initials that fit nobody
    known names an unknown person, which is still a statement.
    """

    UNKNOWN_PREFIX = "unknown:"

    def __init__(self, people: Iterable[Person]):
        self._entries: dict[str, _Entry] = {}
        self._full_exact: dict[tuple[str, ...], set[str]] = {}
        self._full_keyed: dict[tuple[str, ...], set[str]] = {}
        self._surname_exact: dict[tuple[str, ...], set[str]] = {}
        self._surname_keyed: dict[tuple[str, ...], set[str]] = {}
        self._max_full = 1
        for person in people:
            self._add(person)

    def _add(self, person: Person) -> None:
        name_tokens = match_tokens(person.name)
        if not name_tokens:
            return
        entry = self._entries.setdefault(person.id, _Entry())
        base = tuple(t for t in name_tokens if t not in _SUFFIXES)
        for full in {name_tokens, *(match_tokens(a) for a in person.aliases)}:
            if len(full) >= 2:
                self._register(self._full_exact, self._full_keyed, full, person.id)
                self._max_full = max(self._max_full, len(full))
        short = person.short_name or person.name
        if "," in short:
            surname = match_tokens(short.split(",", 1)[0])
        else:
            surname = tuple(t for t in match_tokens(short) if t not in _SUFFIXES)
            # "Arvo Pärt", "D. Scarlatti": a short name that opens with the given name.
            while len(surname) > 1 and (len(surname[0]) == 1 or surname[0] == name_tokens[0]):
                surname = surname[1:]
        if surname:
            entry.surnames.append(surname)
            self._register(self._surname_exact, self._surname_keyed, surname, person.id)
            given = base[: len(base) - len(surname)] if base[-len(surname):] == surname else base[:-1]
            entry.initials = _initials(given)
        if len(match_tokens(short)) >= 2 and "," not in short:
            self._register(self._full_exact, self._full_keyed, match_tokens(short), person.id)

    @staticmethod
    def _register(exact: dict, keyed: dict, tokens: tuple[str, ...], pid: str) -> None:
        exact.setdefault(tokens, set()).add(pid)
        keyed.setdefault(tuple(name_key(t) for t in tokens), set()).add(pid)

    @staticmethod
    def _lookup(exact: dict, keyed: dict, tokens: tuple[str, ...]) -> set[str]:
        found = exact.get(tokens)
        if found:
            return set(found)
        return set(keyed.get(tuple(name_key(t) for t in tokens), ()))

    def surnames(self, person_id: str) -> list[tuple[str, ...]]:
        if person_id.startswith(self.UNKNOWN_PREFIX):
            return [tuple(person_id[len(self.UNKNOWN_PREFIX):].split("-"))]
        entry = self._entries.get(person_id)
        return list(entry.surnames) if entry else []

    def whole(self, tokens: tuple[str, ...]) -> set[str]:
        """People named by exactly these tokens."""
        if not tokens:
            return set()
        found = self._lookup(self._full_exact, self._full_keyed, tokens)
        if found:
            return found
        found = self._lookup(self._surname_exact, self._surname_keyed, tokens)
        if found:
            return found
        # Surname with initials, either side: "j s bach", "bach js", "c p e bach".
        for split in range(1, len(tokens)):
            for initials, surname in ((tokens[:split], tokens[split:]), (tokens[split:], tokens[:split])):
                letters = "".join(t for t in initials if t not in _PARTICLES)
                if not letters.isalpha() or len(letters) > 4 or any(len(t) > 3 for t in initials if t not in _PARTICLES):
                    continue
                bearers = self._lookup(self._surname_exact, self._surname_keyed, surname)
                if not bearers:
                    continue
                fitting = {pid for pid in bearers if self._entries[pid].initials.startswith(letters)}
                return fitting or {self.UNKNOWN_PREFIX + "-".join(surname)}
        return set()

    def credited(self, value: Any) -> set[str]:
        """People a credit field names (``artist``, a contributor, a composer tag).

        The whole field, or each name of a list (``A, B & C``), must be a name:
        ``Herbert von Karajan`` does not name Victor Herbert.
        """
        text = collapse_text(value)
        if not text:
            return set()
        found = self.whole(match_tokens(text))
        if found:
            return found
        for part in re.split(r"\s*(?:,|;|&|/|\band\b|\bfeat\.?|\bwith\b)\s*", text):
            found |= self.whole(match_tokens(part))
        return found

    def stated(self, text: Any) -> tuple[set[str], set[int]]:
        """People a title names, and which of its segments are only a name."""
        people: set[str] = set()
        name_segments: set[int] = set()
        for index, segment in enumerate(credit_segments(text)):
            tokens = match_tokens(segment)
            whole = self.whole(tokens)
            if whole:
                people |= whole
                name_segments.add(index)
                continue
            people |= self.leading(tokens, possessive_only=True)
            people |= self.full_names_within(tokens)
        return people, name_segments

    def leading(self, tokens: tuple[str, ...], *, possessive_only: bool = False) -> set[str]:
        """People named at the start of a segment: ``Beethoven's …``, or ``Beethoven Piano Concerto …``."""
        for size in range(min(self._max_full, len(tokens) - 1), 0, -1):
            head, rest = tokens[:size], tokens[size:]
            if possessive_only and rest[:1] != ("s",):
                continue
            found = self.whole(head)
            if found and not any(pid.startswith(self.UNKNOWN_PREFIX) for pid in found):
                return found
        return set()

    def full_names_within(self, tokens: tuple[str, ...]) -> set[str]:
        found: set[str] = set()
        for size in range(min(self._max_full, len(tokens)), 1, -1):
            for start in range(0, len(tokens) - size + 1):
                found |= self._lookup(self._full_exact, self._full_keyed, tokens[start:start + size])
        return found


def folded_contains(haystack_tokens: Iterable[str], needle: tuple[str, ...]) -> bool:
    """Whether ``needle`` occurs as consecutive tokens of ``haystack_tokens``."""
    hay = tuple(haystack_tokens)
    size = len(needle)
    if not size:
        return False
    keyed = tuple(name_key(t) for t in needle)
    hay_keyed = tuple(name_key(t) for t in hay)
    return any(hay_keyed[i:i + size] == keyed for i in range(0, len(hay) - size + 1))


__all__ = [
    "AMBIGUOUS",
    "Agreement",
    "Comparison",
    "NameIndex",
    "Observation",
    "Person",
    "Level",
    "RESOLVED",
    "SAME_AUDIO",
    "Scale",
    "UNRESOLVED",
    "DurationTolerance",
    "Verdict",
    "assign",
    "compare_all",
    "compare_credits",
    "compare_duration",
    "compare_ids",
    "compare_sets",
    "compare_words",
    "credit_segments",
    "decide",
    "folded_contains",
    "level",
    "name_key",
    "observation_from_deezer",
    "observation_from_track",
]
