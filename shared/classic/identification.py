"""Which work of the catalogue a track is (C45).

Every place Classic recognises music — "Import from Soundsible", the Deezer
search behind a work's interpretations, the releases movements are read from —
asks one question here: which work is this track? The answer comes from the
shared decision in :mod:`shared.identification`, with the work's dimensions:

``composer``
    The composers the track's credits state (:class:`NameIndex`): a composer
    tag; else a title (``Shostakovich - …``, ``…: Rachmaninoff: …``); else the
    track's artists, the release's credits and its title. A composer the work
    itself names (Brahms's *Variations on a Theme by Haydn*) is not another
    composer.
``catalogue``
    Catalogue numbers. An agreeing number outranks a different key or form,
    which arrangements and editions change.
``ordinal``, ``form``, ``key``
    ``No. 2``, ``concerto``, ``C minor``.
``nickname``, ``title``
    A known nickname; the words of the work's own title beyond form, key and
    numbers (``piano`` in *Piano Concerto No. 2*). Both can only agree: titles
    are written in many languages.
``work_mbid``
    A MusicBrainz work tag.

A work is named when it is the only candidate whose agreements no other
candidate's contain, and those agreements name one work rather than a kind of
piece: a composer, or an identifier (catalogue number, nickname, MusicBrainz
work), together with something specific (catalogue number, ordinal, nickname,
title words). ``Piano Concerto No. 2`` with no composer is not a work: thirty
candidates fit it equally.

Decisions derived from this module are stored with
:data:`IDENTIFICATION_VERSION` and recomputed when it changes.
"""

from __future__ import annotations

import re
import threading
from dataclasses import dataclass
from typing import Any, Iterable, Optional

from shared.classic.parser import (
    _FORM_SYNONYMS,
    _NICKNAME_ALIASES,
    _ORDINAL_WORDS,
    _STOP_WORDS,
    CatalogueRef,
    extract_catalogue_numbers,
    extract_forms,
    extract_key_signature,
    extract_nicknames,
    extract_ordinals,
    roman_to_int,
)
from shared.identification import (
    Agreement,
    Comparison,
    Scale,
    level,
    NameIndex,
    Observation,
    Person,
    Verdict,
    compare_sets,
    credit_segments,
    decide,
    folded_contains,
)
from shared.text_utils import collapse_text, match_tokens

# Stored with every decision derived from this module: imported recordings,
# movements read off releases, cached interpretations. Raise it whenever a
# change here can name a different work for the same track.
IDENTIFICATION_VERSION = 1

# Dimensions that name one work rather than a kind of piece.
SPECIFIC = frozenset({"work_mbid", "catalogue", "ordinal", "nickname", "title"})
# Dimensions that name a work without a composer.
IDENTIFYING = frozenset({"work_mbid", "catalogue", "nickname"})

# A composer and a form name a kind of piece; the composer and one specific
# dimension name a work, and so does an identifying dimension on its own.
WORK = Scale(level("work", *({"composer", d} for d in sorted(SPECIFIC)), *({d} for d in sorted(IDENTIFYING))))


# ---------------------------------------------------------------------------
# Titles
# ---------------------------------------------------------------------------

_ROMAN_LEAD_RE = re.compile(r"^(?P<num>[IVX]{1,6})[a-z]?(?:[.):]|\s*[-–—]\s|\s+(?=\S)|$)")
_ARABIC_LEAD_RE = re.compile(r"^(?P<num>\d{1,2})(?:[.)]\s*|\s*[-–—]\s+)(?=\S)")
_SECTION_LEAD_RE = re.compile(
    r"^(?:act|acte|akt|atto|part|pt|teil|partie|movement|mvt|mov|satz|scene|szene)\.?\s*"
    r"(?P<num>[IVX]{1,6}|\d{1,2})\b",
    re.IGNORECASE,
)
_NUMBER_LEAD_RE = re.compile(r"^(?:no|nr|n\.?º|nº)\.?\s*(?P<num>\d{1,3})\b", re.IGNORECASE)
_MOVEMENT_PHRASE_RE = re.compile(
    r"\b(?:(?P<arabic>\d{1,2})(?:st|nd|rd|th|\.)?\s*(?:movement|mvt|satz|mouvement|movimiento)"
    r"|(?P<word>[a-z]+)\s+(?:movement|mouvement|movimiento|satz)"
    r"|(?:movement|mvt|mov|satz)\.?\s*(?P<after>\d{1,2}|[IVX]{1,6}))\b",
    re.IGNORECASE,
)


def _numeral(value: str) -> Optional[int]:
    return int(value) if value.isdigit() else roman_to_int(value)


def _movement_lead(segment: str) -> Optional[int]:
    """The movement number a title segment opens with (``II. Andante``, ``Act I``)."""
    for pattern in (_SECTION_LEAD_RE, _ROMAN_LEAD_RE, _ARABIC_LEAD_RE, _NUMBER_LEAD_RE):
        match = pattern.match(segment)
        if match:
            number = _numeral(match.group("num").upper())
            if number and number <= 99:
                return number
    return None


def _movement_phrase(text: str) -> tuple[Optional[int], str]:
    """``Symphony No. 9, 2nd movement`` → ``(2, "Symphony No. 9,")``."""
    match = _MOVEMENT_PHRASE_RE.search(text)
    if not match:
        return None, text
    if match.group("arabic"):
        number: Optional[int] = int(match.group("arabic"))
    elif match.group("word"):
        number = _ORDINAL_WORDS.get(match.group("word").lower())
        if number is None:
            return None, text
    else:
        number = _numeral(match.group("after").upper())
    return number, collapse_text(text[: match.start()] + " " + text[match.end():])


def _has_work_words(text: str) -> bool:
    return bool(extract_forms(text) or extract_catalogue_numbers(text) or extract_nicknames(text))


@dataclass(frozen=True)
class _TitleParts:
    people: frozenset[str]
    work_text: str
    movement_text: str
    movement_number: Optional[int]


def split_title(text: Any, names: NameIndex) -> _TitleParts:
    """A credit-style title as composers, work and movement.

    ``Shostakovich - Piano Concerto No. 2: II. Andante`` is Shostakovich, the
    work ``Piano Concerto No. 2`` and movement 2, ``Andante``. The movement is
    the first segment that opens with a movement number; everything after it
    belongs to the movement.
    """
    people: set[str] = set()
    work_parts: list[str] = []
    movement_parts: list[str] = []
    movement_number: Optional[int] = None
    for index, segment in enumerate(credit_segments(text)):
        if movement_parts:
            movement_parts.append(segment)
            continue
        tokens = match_tokens(segment)
        whole = names.whole(tokens)
        if whole:
            people |= whole
            continue
        number = _movement_lead(segment)
        if number is not None:
            # "Nocturnes, Op. 9: No. 2 in E-flat": the number continues the opus.
            opus = [r for r in extract_catalogue_numbers(" ".join(work_parts)) if r.system == "op"]
            if _NUMBER_LEAD_RE.match(segment) and opus and all(r.canonical == r.base for r in opus):
                work_parts.append(segment)
                continue
            movement_number = number
            movement_parts.append(segment)
            continue
        people |= names.leading(tokens, possessive_only=True)
        people |= names.full_names_within(tokens)
        if index == 0:
            # "Beethoven Piano Concerto No. 5 …": a composer opening the title of a work.
            lead = names.leading(tokens)
            if lead and _has_work_words(segment):
                people |= lead
        work_parts.append(segment)
    work_text = " ".join(work_parts)
    if movement_number is None:
        movement_number, work_text = _movement_phrase(work_text)
    return _TitleParts(frozenset(people), collapse_text(work_text), ": ".join(movement_parts), movement_number)


# ---------------------------------------------------------------------------
# Claims and features
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class WorkClaims:
    """What a track states about its work."""

    composers: frozenset[str]
    composer_source: str
    work_mbid: str
    refs: tuple[CatalogueRef, ...]
    ordinals: frozenset[int]
    forms: frozenset[str]
    key: Optional[str]
    nicknames: frozenset[str]
    tokens: frozenset[str]
    work_text: str
    movement_number: Optional[int]
    movement_text: str

    @property
    def has_work(self) -> bool:
        return bool(self.work_mbid or self.refs or self.ordinals or self.forms or self.nicknames or self.tokens)


def _text_claims(text: str) -> dict[str, Any]:
    return {
        "refs": tuple(extract_catalogue_numbers(text)),
        "ordinals": frozenset(extract_ordinals(text)),
        "forms": frozenset(extract_forms(text)),
        "key": extract_key_signature(text),
        "nicknames": frozenset(extract_nicknames(text)),
        "tokens": frozenset(match_tokens(text)),
    }


def _has_claims(parts: dict[str, Any]) -> bool:
    return bool(parts["refs"] or parts["ordinals"] or parts["forms"] or parts["nicknames"])


def claims_for(observation: Observation, names: NameIndex) -> WorkClaims:
    title = split_title(observation.title, names)
    album = split_title(observation.album_title, names)

    if observation.composer:
        composers = names.credited(observation.composer) or {
            NameIndex.UNKNOWN_PREFIX + "-".join(match_tokens(observation.composer))
        }
        source = "tag"
    elif title.people:
        composers, source = set(title.people), "title"
    else:
        composers = set(album.people)
        for credit in (*observation.artists, *observation.contributors):
            composers |= names.credited(credit)
        source = "credits" if composers else ""

    work_text = observation.work or title.work_text
    parts = _text_claims(work_text)
    if not observation.work and not _has_claims(parts) and album.work_text:
        # "I. Allegro con brio" on "Beethoven: Symphony No. 5": the release names the work.
        work_text = collapse_text(f"{work_text} {album.work_text}")
        parts = _text_claims(work_text)

    movement_number = observation.movement_number or title.movement_number
    return WorkClaims(
        composers=frozenset(composers),
        composer_source=source,
        work_mbid=observation.work_mbid,
        work_text=work_text,
        movement_number=movement_number,
        movement_text=observation.movement or title.movement_text,
        **parts,
    )


_KEY_WORDS = frozenset({
    "major", "minor", "flat", "sharp", "dur", "moll", "mayor", "menor", "majeur", "mineur",
    "bemol", "sostenido", "diese", "do", "re", "mi", "fa", "sol", "si", "ut",
    "a", "b", "c", "d", "e", "f", "g", "h", "is", "es",
})
_CATALOGUE_WORDS = frozenset({
    "op", "opus", "bwv", "k", "kv", "hob", "rv", "hwv", "twv", "zwv", "woo", "wab", "trv",
    "wwv", "mwv", "cnw", "sz", "bb", "kk", "fp", "jw", "cd", "s", "l", "posth",
})
_FORM_WORDS = frozenset(tok for synonyms in _FORM_SYNONYMS.values() for syn in synonyms for tok in syn.split())
_ORDINAL_TOKENS = frozenset(_ORDINAL_WORDS)
_GENERIC = _STOP_WORDS | _KEY_WORDS | _CATALOGUE_WORDS | _FORM_WORDS | _ORDINAL_TOKENS | frozenset({
    "nos", "nº", "n", "º", "for", "a", "an", "on", "to", "from", "by", "zu", "fur", "pour", "per", "et", "e", "y",
    "il", "les", "der", "die", "das", "des", "du", "dem", "op", "version", "arr", "arranged",
})


_NICKNAME_SPAN_RE = re.compile(r"\([^)]*\)|[\"“‘][^\"”’]*[\"”’]")


def _distinctive(title: str, composer_tokens: frozenset[str]) -> frozenset[str]:
    """The words of a title that name this work: not its form, key, numbers or nickname.

    A nickname (``(Emperor)``, ``"Moonlight"``) is compared on its own; a
    track that omits it still names the work.
    """
    return frozenset(
        t for t in match_tokens(_NICKNAME_SPAN_RE.sub(" ", title))
        if t not in _GENERIC and t not in composer_tokens and not t.isdigit() and roman_to_int(t.upper()) is None
    )


@dataclass(frozen=True)
class WorkFeatures:
    """What a catalogue work is, in the terms claims are compared in."""

    id: str
    mbid: str
    composer_id: str
    refs: tuple[CatalogueRef, ...]
    ordinals: frozenset[int]
    forms: frozenset[str]
    key: Optional[str]
    nicknames: frozenset[str]
    distinctive: tuple[frozenset[str], ...]
    title_sequences: tuple[tuple[str, ...], ...]
    rank: tuple[Any, ...]


def features_for(work: dict[str, Any], composer_name: str = "") -> WorkFeatures:
    titles = work.get("titles") if isinstance(work.get("titles"), dict) else {}
    variants = [
        str(v) for v in dict.fromkeys([work.get("title"), work.get("title_original"), *titles.values()]) if v
    ]
    joined = " ".join(variants)
    labels = " ".join(str(v) for v in (joined, work.get("catalogue_number"), work.get("nickname")) if v)
    refs: list[CatalogueRef] = []
    for ref in extract_catalogue_numbers(f"{joined} {work.get('catalogue_number') or ''}"):
        if ref.canonical not in {r.canonical for r in refs}:
            refs.append(ref)
    composer_tokens = frozenset(match_tokens(composer_name))
    movements = work.get("movements") or []
    return WorkFeatures(
        id=str(work["id"]),
        mbid=str(work.get("mbid") or ""),
        composer_id=str(work.get("composer_id") or ""),
        refs=tuple(refs),
        ordinals=frozenset(n for v in variants for n in extract_ordinals(v)),
        forms=frozenset(extract_forms(joined)),
        key=work.get("key") or extract_key_signature(joined),
        nicknames=frozenset(extract_nicknames(labels)),
        distinctive=tuple(d for v in variants if (d := _distinctive(v, composer_tokens))),
        title_sequences=tuple(match_tokens(v) for v in variants),
        rank=(
            work.get("movements_source") != "curated",
            not movements,
            not work.get("recommended"),
            not work.get("popular"),
            str(work["id"]),
        ),
    )


# ---------------------------------------------------------------------------
# Comparison
# ---------------------------------------------------------------------------

_GENERIC_SYSTEMS = frozenset({"op", "woo"})


def compare_catalogue(
    observed: Iterable[CatalogueRef],
    expected: Iterable[CatalogueRef],
    *,
    composer_id: str = "",
    owners: Optional[dict[str, frozenset[str]]] = None,
) -> Agreement:
    """Catalogue numbers of a track against those of a work.

    ``owners`` maps a catalogue system to the composers whose works the
    catalogue numbers (BWV: J.S. Bach; K.: Mozart and Scarlatti), read from the
    catalogue itself. A track numbered in a system its work's composer is not
    numbered in names another composer's work.
    """
    obs = list(observed)
    work = list(expected)
    if obs and owners and composer_id:
        work_systems = {r.system for r in work}
        for ref in obs:
            owned_by = owners.get(ref.system)
            if (
                ref.system not in _GENERIC_SYSTEMS
                and ref.system not in work_systems
                and owned_by
                and composer_id not in owned_by
            ):
                return Agreement.CONFLICT
    if not obs or not work:
        return Agreement.UNKNOWN
    work_canon = {r.canonical for r in work}
    by_system: dict[str, set[str]] = {}
    for ref in work:
        by_system.setdefault(ref.system, set()).add(ref.canonical)
    agree = False
    for ref in obs:
        if ref.canonical in work_canon:
            agree = True
        elif ref.system in by_system:
            known = by_system[ref.system]
            if ref.canonical == ref.base and any(wc.startswith(ref.base + ":") for wc in known):
                continue  # "Op. 27" of a work that is "Op. 27 No. 2": not a contradiction, not a match.
            if any(ref.canonical.startswith(wc + ":") for wc in known):
                agree = True
            else:
                return Agreement.CONFLICT
    if agree:
        return Agreement.AGREE
    own_obs = {r.system for r in obs} - _GENERIC_SYSTEMS
    own_work = set(by_system) - _GENERIC_SYSTEMS
    if own_obs and own_work and not own_obs & own_work:
        # Hob. against S.: catalogues of different composers.
        return Agreement.CONFLICT
    return Agreement.UNKNOWN


def compare(
    claims: WorkClaims,
    work: WorkFeatures,
    names: NameIndex,
    owners: Optional[dict[str, frozenset[str]]] = None,
) -> dict[str, Agreement]:
    dims: dict[str, Agreement] = {}
    if claims.work_mbid and work.mbid:
        dims["work_mbid"] = Agreement.AGREE if claims.work_mbid == work.mbid else Agreement.CONFLICT
    if claims.composers:
        if work.composer_id in claims.composers:
            dims["composer"] = Agreement.AGREE
        else:
            others = [
                pid for pid in claims.composers
                if not any(folded_contains(seq, surname) for seq in work.title_sequences for surname in names.surnames(pid))
            ]
            dims["composer"] = Agreement.CONFLICT if others else Agreement.UNKNOWN
    catalogue = compare_catalogue(claims.refs, work.refs, composer_id=work.composer_id, owners=owners)
    dims["catalogue"] = catalogue
    dims["ordinal"] = compare_sets(claims.ordinals, work.ordinals)
    form = compare_sets(claims.forms, work.forms)
    key = (
        Agreement.UNKNOWN if not (claims.key and work.key)
        else Agreement.AGREE if claims.key == work.key else Agreement.CONFLICT
    )
    if catalogue is Agreement.AGREE:
        # The catalogue number names the work; an arrangement or edition changes its form or key.
        form = Agreement.UNKNOWN if form is Agreement.CONFLICT else form
        key = Agreement.UNKNOWN if key is Agreement.CONFLICT else key
    dims["form"] = form
    dims["key"] = key
    if claims.nicknames & work.nicknames:
        dims["nickname"] = Agreement.AGREE
    if any(d <= claims.tokens for d in work.distinctive):
        dims["title"] = Agreement.AGREE
    return dims


# ---------------------------------------------------------------------------
# Movements
# ---------------------------------------------------------------------------

_TEMPO_WORDS = frozenset({"allegro", "andante", "adagio", "presto"})


def assign_movement(claims: WorkClaims, movements: Iterable[dict[str, Any]]) -> Optional[int]:
    """The movement of the work a track is: its number, else the movement its title names."""
    listed = list(movements or [])
    number = claims.movement_number
    if not listed:
        return number
    if len(listed) == 1:
        return int(listed[0].get("position") or 1)
    if number and 1 <= number <= len(listed):
        return number
    said = set(match_tokens(claims.movement_text))
    if not said:
        return None
    best: Optional[int] = None
    best_overlap = 0.0
    for movement in listed:
        position = int(movement.get("position") or 0)
        tokens = set(match_tokens(movement.get("title") or ""))
        shared = said & tokens
        if not tokens or not shared:
            continue
        overlap = len(shared) / len(tokens) + (0.3 if shared - _TEMPO_WORDS else 0.0)
        if overlap > best_overlap and overlap >= 0.45:
            best_overlap, best = overlap, position
    return best


# ---------------------------------------------------------------------------
# The identifier
# ---------------------------------------------------------------------------


@dataclass(frozen=True)
class WorkIdentification:
    verdict: Verdict
    work: Optional[dict[str, Any]]
    movement: Optional[int]
    claims: WorkClaims

    @property
    def work_id(self) -> Optional[str]:
        return self.verdict.entity_id

    @property
    def strength(self) -> int:
        return len(self.verdict.agreed)

    @property
    def basis(self) -> str:
        """What named the work, in one word: the strongest agreement the decision rested on."""
        agreed = self.verdict.agreed
        if "work_mbid" in agreed:
            return "work_mbid"
        if "composer" in agreed:
            return {"tag": "composer_tag", "title": "composer_in_title"}.get(self.claims.composer_source, "composer_credit")
        if "catalogue" in agreed:
            return "catalogue_number"
        return "nickname" if "nickname" in agreed else ""

    def evidence(self) -> list[str]:
        out = [self.verdict.status, self.verdict.reason]
        if self.claims.composer_source:
            out.append(f"composer_from:{self.claims.composer_source}")
        out += sorted(f"agree:{dim}" for dim in self.verdict.agreed)
        if self.verdict.status != "resolved" and self.verdict.front:
            out.append("candidates:" + ",".join(self.verdict.front[:6]))
        return out


_FEATURES_LOCK = threading.Lock()
_FEATURES: dict[tuple[str, str], tuple[float, WorkFeatures, dict[str, Any]]] = {}


class WorkIdentifier:
    """Names the catalogue work of tracks, reading candidates from ``catalogue``."""

    def __init__(self, catalogue: Any):
        self.catalogue = catalogue
        composers = catalogue.all_composers()
        self._composer_names = {c["id"]: c["name"] for c in composers}
        self.names = NameIndex(
            Person(c["id"], c["name"], c.get("short_name") or "", tuple(c.get("aliases") or ()))
            for c in composers
        )
        self._candidates: dict[tuple[Any, ...], list[Any]] = {}
        self.owners = catalogue.catalogue_system_owners()

    def claims(self, observation: Observation) -> WorkClaims:
        return claims_for(observation, self.names)

    def _features(self, row: Any) -> tuple[WorkFeatures, dict[str, Any]]:
        key = (str(getattr(self.catalogue, "db_path", "")), str(row["id"]))
        updated = float(row["updated_at"] or 0)
        with _FEATURES_LOCK:
            hit = _FEATURES.get(key)
        if hit and hit[0] == updated:
            return hit[1], hit[2]
        work = self.catalogue.row_to_work(row)
        features = features_for(work, self._composer_names.get(work["composer_id"], ""))
        with _FEATURES_LOCK:
            _FEATURES[key] = (updated, features, work)
        return features, work

    def _candidate_rows(self, claims: WorkClaims) -> list[Any]:
        real = sorted(c for c in claims.composers if not c.startswith(NameIndex.UNKNOWN_PREFIX))
        surnames = sorted({" ".join(s) for c in claims.composers for s in self.names.surnames(c)})
        if claims.composers:
            request: tuple[Any, ...] = ("composers", tuple(real), tuple(surnames), claims.work_mbid)
        else:
            phrases = sorted({alias for n in claims.nicknames for alias in _NICKNAME_ALIASES.get(n, ())})
            forms = sorted({syn for f in claims.forms for syn in _FORM_SYNONYMS.get(f, ())}) if claims.ordinals else []
            request = (
                "open",
                tuple(sorted(r.canonical for r in claims.refs)),
                tuple(phrases),
                tuple(forms),
                claims.work_mbid,
            )
        rows = self._candidates.get(request)
        if rows is None:
            if request[0] == "composers":
                rows = self.catalogue.identification_rows(
                    composer_ids=real, title_names=surnames, mbid=claims.work_mbid,
                )
            else:
                rows = self.catalogue.identification_rows(
                    catalogue_keys=request[1], phrases=request[2], forms=request[3], mbid=claims.work_mbid,
                )
            self._candidates[request] = rows
        return rows

    def identify(self, observation: Observation) -> WorkIdentification:
        claims = self.claims(observation)
        rows = self._candidate_rows(claims) if claims.has_work else []
        features: dict[str, WorkFeatures] = {}
        works: dict[str, dict[str, Any]] = {}
        comparisons: list[Comparison] = []
        for row in rows:
            feat, work = self._features(row)
            if claims.ordinals and not claims.composers and not claims.refs and not claims.nicknames:
                if not claims.ordinals & feat.ordinals:
                    continue
            features[feat.id] = feat
            works[feat.id] = work
            comparisons.append(Comparison(feat.id, compare(claims, feat, self.names, self.owners)))

        def same_work(a: Comparison, b: Comparison) -> bool:
            # Two catalogue rows of one composer agreeing on one catalogue number are one work.
            fa, fb = features[a.candidate_id], features[b.candidate_id]
            return (
                fa.composer_id == fb.composer_id
                and "catalogue" in a.agreed and "catalogue" in b.agreed
                and bool({r.canonical for r in fa.refs} & {r.canonical for r in fb.refs})
            )

        verdict = decide(
            comparisons,
            WORK,
            same_entity=same_work,
            representative=lambda c: features[c.candidate_id].rank,
        )
        work = works.get(verdict.entity_id) if verdict.entity_id else None
        movement = assign_movement(claims, work.get("movements") or []) if work else None
        return WorkIdentification(verdict=verdict, work=work, movement=movement, claims=claims)

    def relate(self, observation: Observation, work: dict[str, Any]) -> tuple[Agreement, WorkClaims]:
        """Whether ``observation`` is ``work``, given that the work is already known.

        Agrees when the track is identified as the work, or states enough of it
        on its own (an upload titled ``II. Andante`` on the album ``Tchaikovsky:
        Symphony No. 5``). Conflicts when anything it states contradicts the
        work, or when it is identified as another work: ``New World Symphony
        (Largo)`` is Dvořák's, whatever its running time.
        """
        found = self.identify(observation)
        if found.work_id == work["id"]:
            return Agreement.AGREE, found.claims
        features = features_for(work, self._composer_names.get(str(work.get("composer_id") or ""), ""))
        against = Comparison(work["id"], compare(found.claims, features, self.names, self.owners))
        if against.conflicts or (found.verdict.resolved and "catalogue" not in against.agreed):
            return Agreement.CONFLICT, found.claims
        return (Agreement.AGREE if WORK.grade(against) else Agreement.UNKNOWN), found.claims


def clear_feature_cache() -> None:
    with _FEATURES_LOCK:
        _FEATURES.clear()
