"""Classical-aware metadata, query, and track-to-work parsing and matching (C9, C7, C8)."""

from __future__ import annotations

import re
from dataclasses import dataclass, field
from typing import Any, Iterable, Optional

from shared.text_utils import collapse_text, fold_text, match_tokens

_ROMAN_MAP = {"I": 1, "V": 5, "X": 10, "L": 50, "C": 100}


def roman_to_int(token: str) -> Optional[int]:
    """Parse an uppercase Roman numeral (1..100), returning ``None`` if invalid."""
    clean = str(token or "").strip().rstrip(".").upper()
    if not clean or not re.fullmatch(r"[IVXLC]+", clean):
        return None
    total = 0
    prev = 0
    for ch in reversed(clean):
        val = _ROMAN_MAP.get(ch)
        if val is None:
            return None
        if val < prev:
            total -= val
        else:
            total += val
            prev = val
    return total if 1 <= total <= 100 else None


# ---------------------------------------------------------------------------
# Catalogue numbers
# ---------------------------------------------------------------------------

_HOB_RE = re.compile(
    r"\bHob\.?\s*([IVXLCDM]+(?:[a-z])?)\s*[:/\-]\s*(\d+[a-z]?)\b",
    re.IGNORECASE,
)

# Multi-letter catalogue systems plus carefully anchored single-letter ones.
_CATALOGUE_RE = re.compile(
    r"\b(?P<sys>"
    r"Opus|Op|BWV|KV|K|Hob|RV|HWV|TWV|ZWV|WoO|WAB|TrV|WWV|MWV|CNW|Sz|BB|Kk|FP|JW|CD|S|D|L|B|H"
    r")\.?\s*(?P<num>(?:[A-Z]\s+)?\d+[a-z]?)"
    r"(?:\s*(?:,?\s*(?:No|Nr|n\.?º|nº|#)\.?\s*(?P<sub_no>\d+[a-z]?)|[:/]\s*(?P<sub_sep>[A-Za-z]?\d+[a-z]?)))?",
    re.IGNORECASE,
)

_SYSTEM_CANONICAL = {
    "opus": "op",
    "op": "op",
    "bwv": "bwv",
    "kv": "k",
    "k": "k",
    "hob": "hob",
    "rv": "rv",
    "hwv": "hwv",
    "twv": "twv",
    "zwv": "zwv",
    "woo": "woo",
    "wab": "wab",
    "trv": "trv",
    "wwv": "wwv",
    "mwv": "mwv",
    "cnw": "cnw",
    "sz": "sz",
    "bb": "bb",
    "kk": "kk",
    "fp": "fp",
    "jw": "jw",
    "cd": "cd",
    "s": "s",
    "d": "d",
    "l": "l",
    "b": "b",
    "h": "h",
}

_AMBIGUOUS_SINGLE_LETTER = frozenset({"s", "d", "l", "b", "h"})


@dataclass(frozen=True)
class CatalogueRef:
    system: str
    canonical: str
    base: str
    raw: str


def extract_catalogue_numbers(text: object) -> list[CatalogueRef]:
    """Extract normalized classical catalogue numbers (`op:67`, `bwv:988`, `hob:viie:1`, ...)."""
    source = collapse_text(text)
    if not source:
        return []
    refs: list[CatalogueRef] = []
    seen: set[str] = set()
    masked_spans: list[tuple[int, int]] = []

    for match in _HOB_RE.finditer(source):
        grp = match.group(1).lower()
        num = match.group(2).lower()
        canonical = f"hob:{grp}:{num}"
        base = f"hob:{grp}"
        if canonical not in seen:
            seen.add(canonical)
            refs.append(CatalogueRef(system="hob", canonical=canonical, base=base, raw=match.group(0)))
        masked_spans.append(match.span())

    for match in _CATALOGUE_RE.finditer(source):
        start, end = match.span()
        if any(s <= start < e for s, e in masked_spans):
            continue
        sys_raw = match.group("sys").lower()
        system = _SYSTEM_CANONICAL.get(sys_raw, sys_raw)
        # Skip single-letter false positives inside phrases like "Book 1" or "CD 2"
        # unless dotted or followed by a known classical pattern; require dot or >=2 digits
        # or explicit space for D./S./L./B./H.
        raw_token = match.group(0)
        num_raw = match.group("num")
        if system in _AMBIGUOUS_SINGLE_LETTER and "." not in match.group(0)[:4]:
            # Only accept bare "D 911" / "S 178" when number >= 10
            num_digits = re.match(r"\d+", num_raw)
            if not num_digits or int(num_digits.group(0)) < 10:
                continue
        if sys_raw == "cd" and re.match(r"^\d+$", num_raw) and int(num_raw) <= 20:
            # Avoid "CD 1" / "CD 2" disc labels masquerading as catalogue numbers.
            continue
        num = re.sub(r"\s+", ":", num_raw.strip()).lower()
        sub = (match.group("sub_no") or match.group("sub_sep") or "").lower()
        base = f"{system}:{num}"
        canonical = f"{base}:{sub}" if sub else base
        if canonical not in seen:
            seen.add(canonical)
            refs.append(CatalogueRef(system=system, canonical=canonical, base=base, raw=raw_token))

    return refs


def strip_catalogue_spans(text: str) -> str:
    """Mask catalogue spans (including `Op. 27, No. 2`) before extracting work ordinals."""
    cleaned = _HOB_RE.sub(" ", text)
    return _CATALOGUE_RE.sub(" ", cleaned)


# ---------------------------------------------------------------------------
# Musical keys (multilingual)
# ---------------------------------------------------------------------------

_NOTE_MAP = {
    "c": "C", "do": "C", "ut": "C",
    "d": "D", "re": "D", "ré": "D",
    "e": "E", "mi": "E",
    "f": "F", "fa": "F",
    "g": "G", "sol": "G",
    "a": "A", "la": "A",
    "b": "B", "si": "B", "h": "B",
}

_KEY_EN_RE = re.compile(
    r"\b([A-Ga-g])(?:\s*[-\s]?\s*(sharp|flat|#|\u266f|b|\u266d))?\s+(major|minor)\b",
    re.IGNORECASE,
)
_KEY_ES_FR_RE = re.compile(
    r"\b(do|ut|re|ré|mi|fa|sol|la|si)(?:\s+(sostenido|bemol|di[eè]se|b[eé]mol))?\s+"
    r"(mayor|menor|majeur|mineur)\b",
    re.IGNORECASE,
)
_KEY_DE_RE = re.compile(
    r"\b([A-Ha-h])(is|es|s)?[-\s]?(dur|moll)\b",
    re.IGNORECASE,
)


def extract_key_signature(text: object) -> Optional[str]:
    """Extract canonical English key (`C minor`, `E-flat major`, `F-sharp minor`) or ``None``."""
    source = collapse_text(text)
    if not source:
        return None

    m_en = _KEY_EN_RE.search(source)
    if m_en:
        note = m_en.group(1).upper()
        acc = (m_en.group(2) or "").lower()
        mode = m_en.group(3).lower()
        if acc in ("sharp", "#", "\u266f"):
            note = f"{note}-sharp"
        elif acc in ("flat", "b", "\u266d"):
            note = f"{note}-flat"
        return f"{note} {mode}"

    m_es = _KEY_ES_FR_RE.search(source)
    if m_es:
        note = _NOTE_MAP.get(fold_text(m_es.group(1)), m_es.group(1).upper())
        acc = fold_text(m_es.group(2) or "")
        if acc in ("sostenido", "diese"):
            note = f"{note}-sharp"
        elif acc == "bemol":
            note = f"{note}-flat"
        mode_raw = fold_text(m_es.group(3))
        mode = "major" if mode_raw in ("mayor", "majeur") else "minor"
        return f"{note} {mode}"

    m_de = _KEY_DE_RE.search(source)
    if m_de:
        raw_letter = m_de.group(1)
        acc = (m_de.group(2) or "").lower()
        mode = "major" if m_de.group(3).lower() == "dur" else "minor"
        if raw_letter.lower() == "b" and not acc:
            note = "B-flat"
        elif raw_letter.lower() == "h" and not acc:
            note = "B"
        else:
            note = raw_letter.upper()
            if acc == "is":
                note = f"{note}-sharp"
            elif acc in ("es", "s"):
                if note == "A" and acc == "s":
                    note = "A-flat"
                elif note == "E" and acc == "s":
                    note = "E-flat"
                else:
                    note = f"{note}-flat"
        return f"{note} {mode}"

    return None


# ---------------------------------------------------------------------------
# Ordinals, forms, nicknames, compilations
# ---------------------------------------------------------------------------

_ORDINAL_RE = re.compile(
    r"(?:\b(?:no|nr|n\.?º|nº)\.?\s*|#)(\d+)\b",
    re.IGNORECASE,
)

_ORDINAL_WORDS = {
    "first": 1, "1st": 1, "primera": 1, "primero": 1, "premiere": 1, "erste": 1,
    "second": 2, "2nd": 2, "segunda": 2, "segundo": 2, "deuxieme": 2, "zweite": 2,
    "third": 3, "3rd": 3, "tercera": 3, "tercero": 3, "troisieme": 3, "dritte": 3,
    "fourth": 4, "4th": 4, "cuarta": 4, "cuarto": 4, "quatrieme": 4, "vierte": 4,
    "fifth": 5, "5th": 5, "quinta": 5, "quinto": 5, "cinquieme": 5, "funfte": 5,
    "sixth": 6, "6th": 6, "sexta": 6, "sexto": 6, "sixieme": 6, "sechste": 6,
    "seventh": 7, "7th": 7, "septima": 7, "septimo": 7, "septieme": 7, "siebte": 7,
    "eighth": 8, "8th": 8, "octava": 8, "octavo": 8, "huitieme": 8, "achte": 8,
    "ninth": 9, "9th": 9, "novena": 9, "noveno": 9, "neuvieme": 9, "neunte": 9,
    "tenth": 10, "10th": 10, "decima": 10, "decimo": 10,
}

_FORM_SYNONYMS: dict[str, tuple[str, ...]] = {
    "symphony": ("symphony", "symphonies", "sinfonia", "sinfonias", "symphonie", "sinfonie"),
    "concerto": ("concerto", "concertos", "concierto", "conciertos", "konzert"),
    "sonata": ("sonata", "sonatas", "sonate"),
    "quartet": ("quartet", "quartets", "cuarteto", "cuartetos", "quatuor", "quartett"),
    "quintet": ("quintet", "quintets", "quinteto", "quintette"),
    "trio": ("trio", "trios"),
    "mass": ("mass", "masses", "misa", "misas", "missa", "messe"),
    "requiem": ("requiem",),
    "opera": ("opera", "operas"),
    "lied": ("lied", "lieder", "song cycle", "winterreise", "dichterliebe"),
    "prelude": ("prelude", "preludes", "preludio", "preludios", "praludium"),
    "fugue": ("fugue", "fugues", "fuga", "fugas", "fuge"),
    "nocturne": ("nocturne", "nocturnes", "nocturno", "nocturnos"),
    "etude": ("etude", "etudes", "estudio", "estudios"),
    "variations": ("variations", "variation", "variaciones", "variationen"),
    "suite": ("suite", "suites"),
    "partita": ("partita", "partitas"),
    "cantata": ("cantata", "cantatas", "kantate"),
    "oratorio": ("oratorio", "oratorios"),
    "vespers": ("vespers", "visperas", "vigil", "vesper"),
    "overture": ("overture", "overtures", "obertura", "ouverture"),
    "waltz": ("waltz", "waltzes", "vals", "valses", "walzer"),
    "ballade": ("ballade", "ballades", "balada"),
    "scherzo": ("scherzo", "scherzi"),
    "rhapsody": ("rhapsody", "rhapsodies", "rapsodia"),
    "motet": ("motet", "motets", "motete"),
    "stabat_mater": ("stabat mater",),
    "magnificat": ("magnificat",),
    "passion": ("passion", "pasion"),
}

_FORM_LOOKUP: dict[str, str] = {
    syn: canonical
    for canonical, synonyms in _FORM_SYNONYMS.items()
    for syn in synonyms
}

_NICKNAME_ALIASES: dict[str, tuple[str, ...]] = {
    "moonlight": ("moonlight", "claro de luna", "mondschein", "clair de lune"),
    "eroica": ("eroica", "heroica"),
    "pastoral": ("pastoral", "pastorale"),
    "choral": ("choral", "coral"),
    "emperor": ("emperor", "emperador", "kaiser"),
    "pathetique": ("pathetique", "patetica"),
    "goldberg": ("goldberg",),
    "jupiter": ("jupiter",),
    "four_seasons": ("four seasons", "cuatro estaciones", "quattro stagioni"),
    "new_world": ("new world", "nuevo mundo", "aus der neuen welt"),
    "unfinished": ("unfinished", "inacabada", "inconclusa", "unvollendete"),
    "winterreise": ("winterreise", "winter journey", "viaje de invierno"),
    "vespers": ("all-night vigil", "vespers", "visperas", "всенощное бдение"),
    "missa_votiva": ("missa votiva",),
    "lamour_de_loin": ("l amour de loin", "amour de loin"),
    "kreutzer": ("kreutzer",),
    "trout": ("trout", "la trucha", "forelle"),
    "death_and_maiden": ("death and the maiden", "la muerte y la doncella"),
    "brandenburg": ("brandenburg", "brandeburgo"),
    "planets": ("planets", "los planetas"),
    "rite_of_spring": ("rite of spring", "consagracion de la primavera", "sacre du printemps"),
    "messiah": ("messiah", "mesias"),
    "swan_lake": ("swan lake", "lago de los cisnes"),
    "nutcracker": ("nutcracker", "cascanueces"),
    "bolero": ("bolero",),
    "firebird": ("firebird", "pajaro de fuego"),
    "enigma": ("enigma variations", "enigma"),
    "pictures_exhibition": ("pictures at an exhibition", "cuadros de una exposicion"),
    "scheherazade": ("scheherazade", "sherezade"),
    "carmina_burana": ("carmina burana",),
    "canon_d": ("canon in d", "pachelbel canon"),
    "spring": ("spring", "fruhling"),
    "appassionata": ("appassionata",),
    "waldstein": ("waldstein",),
    "eine_kleine": ("eine kleine nachtmusik", "serenade"),
    "well_tempered": ("well-tempered clavier", "clave bien temperado", "wohltemperierte"),
    "art_of_fugue": ("art of fugue", "arte de la fuga", "kunst der fuge"),
}

_COMPILATION_ALBUM_PATTERNS = (
    "greatest hits",
    "best of",
    "essential",
    "essentials",
    "very best",
    "masterpieces",
    "highlights",
    "gold collection",
    "ultimate",
    "top 100",
    "100 classical",
    "50 classical",
    "classical relax",
    "relaxing classical",
    "classical for ",
    "study music",
    "sleep music",
    "chillout",
    "meditation",
    "favourites",
    "favorites",
    "most famous",
    "lo mejor de",
    "grandes exitos",
    "clasica para",
    "anniversary edition",
)


def is_compilation_album_title(title: object) -> bool:
    folded = fold_text(title)
    if not folded:
        return False
    return any(pattern in folded for pattern in _COMPILATION_ALBUM_PATTERNS)


def extract_ordinals(text: object) -> list[int]:
    """Extract work ordinals (`No. 5`, `Fifth`, `#9`), excluding Op./No. pairs."""
    masked = strip_catalogue_spans(collapse_text(text))
    found: list[int] = []
    seen: set[int] = set()
    for match in _ORDINAL_RE.finditer(masked):
        val = int(match.group(1))
        if 1 <= val <= 150 and val not in seen:
            seen.add(val)
            found.append(val)
    for tok in match_tokens(masked):
        if tok in _ORDINAL_WORDS:
            val = _ORDINAL_WORDS[tok]
            if val not in seen:
                seen.add(val)
                found.append(val)
    return found


def extract_forms(text: object) -> list[str]:
    folded = " " + fold_text(text) + " "
    tokens = set(match_tokens(text))
    found: list[str] = []
    for canonical, synonyms in _FORM_SYNONYMS.items():
        if any((" " + syn + " " in folded) or (syn in tokens) for syn in synonyms):
            found.append(canonical)
    return found


def extract_nicknames(text: object) -> list[str]:
    folded = " " + fold_text(text) + " "
    found: list[str] = []
    for canonical, aliases in _NICKNAME_ALIASES.items():
        if any(alias in folded for alias in aliases):
            found.append(canonical)
    return found


@dataclass
class ParsedClassicalQuery:
    raw: str
    folded: str
    tokens: tuple[str, ...]
    catalogue_refs: list[CatalogueRef] = field(default_factory=list)
    key: Optional[str] = None
    ordinals: list[int] = field(default_factory=list)
    forms: list[str] = field(default_factory=list)
    nicknames: list[str] = field(default_factory=list)
    free_tokens: tuple[str, ...] = ()

    def to_dict(self) -> dict[str, Any]:
        return {
            "raw": self.raw,
            "catalogue_numbers": [ref.canonical for ref in self.catalogue_refs],
            "key": self.key,
            "ordinals": self.ordinals,
            "forms": self.forms,
            "nicknames": self.nicknames,
            "free_tokens": list(self.free_tokens),
        }


_STOP_WORDS = frozenset({"in", "en", "de", "la", "le", "el", "the", "of", "for", "and", "und", "with", "con", "no", "nr", "op"})


def parse_classical_query(query: object) -> ParsedClassicalQuery:
    raw = collapse_text(query)
    folded = fold_text(raw)
    refs = extract_catalogue_numbers(raw)
    key = extract_key_signature(raw)
    ordinals = extract_ordinals(raw)
    forms = extract_forms(raw)
    nicknames = extract_nicknames(raw)
    tokens = match_tokens(raw)
    cat_tokens = set()
    for ref in refs:
        cat_tokens.update(match_tokens(ref.raw))
    free = tuple(tok for tok in tokens if tok not in _STOP_WORDS and tok not in cat_tokens)
    return ParsedClassicalQuery(
        raw=raw,
        folded=folded,
        tokens=tokens,
        catalogue_refs=refs,
        key=key,
        ordinals=ordinals,
        forms=forms,
        nicknames=nicknames,
        free_tokens=free,
    )


# ---------------------------------------------------------------------------
# Track title & movement parsing
# ---------------------------------------------------------------------------

_COMPOSER_PREFIX_RE = re.compile(r"^([^:]{2,48}):\s+(.+)$")
_ROMAN_MOVEMENT_RE = re.compile(
    r"(?:^|[:\-–—/]\s*|\s+)([IVXLCDM]{1,5})([a-z])?(?:\.|\)|\s+-|\s+)(.+)$"
)
_ARABIC_MOVEMENT_RE = re.compile(
    r"(?:^|[:\-–—/]\s*|\bMov(?:ement)?\.?\s*|\bNo\.?\s*)(\d{1,2})\s*[\.\):\-]\s*(.+)$",
    re.IGNORECASE,
)


@dataclass
class ParsedTrackTitle:
    raw: str
    composer_prefix: str
    work_part: str
    movement_part: str
    movement_number: Optional[int]
    parsed_work: ParsedClassicalQuery


def parse_track_title(title: object, composer_name: str = "") -> ParsedTrackTitle:
    raw = collapse_text(title)
    composer_prefix = ""
    rest = raw
    m_pref = _COMPOSER_PREFIX_RE.match(raw)
    if m_pref:
        prefix = collapse_text(m_pref.group(1))
        # Avoid treating "Symphony No. 5: I. Allegro" as composer prefix
        if not extract_forms(prefix) and not extract_catalogue_numbers(prefix):
            if not composer_name or any(tok in fold_text(prefix) for tok in match_tokens(composer_name)):
                composer_prefix = prefix
                rest = collapse_text(m_pref.group(2))

    work_part = rest
    movement_part = ""
    movement_number: Optional[int] = None

    if ":" in rest:
        left, right = rest.split(":", 1)
        if not extract_catalogue_numbers(left + ":" + right.split()[0] if right else left):
            work_part = collapse_text(left)
            movement_part = collapse_text(right)

    target_for_mvt = movement_part or rest
    m_rom = _ROMAN_MOVEMENT_RE.search(target_for_mvt)
    if m_rom:
        num = roman_to_int(m_rom.group(1))
        if num is not None:
            movement_number = num
            if not movement_part:
                idx = m_rom.start()
                work_part = collapse_text(rest[:idx]) or rest
                movement_part = collapse_text(f"{m_rom.group(1)}. {m_rom.group(3)}")
    else:
        m_ar = _ARABIC_MOVEMENT_RE.search(target_for_mvt)
        if m_ar:
            movement_number = int(m_ar.group(1))
            if not movement_part:
                idx = m_ar.start()
                work_part = collapse_text(rest[:idx]) or rest
                movement_part = collapse_text(m_ar.group(2))

    return ParsedTrackTitle(
        raw=raw,
        composer_prefix=composer_prefix,
        work_part=work_part,
        movement_part=movement_part,
        movement_number=movement_number,
        parsed_work=parse_classical_query(work_part or rest),
    )


def _composer_surname(composer_name: str) -> str:
    tokens = match_tokens(composer_name)
    return tokens[-1] if tokens else ""


def _match_movement_index(
    parsed: ParsedTrackTitle,
    movements: Iterable[dict[str, Any]],
) -> Optional[int]:
    mvt_list = list(movements)
    if not mvt_list:
        return None
    # Single-movement work matches position 1 whenever track belongs to the work.
    if len(mvt_list) == 1:
        return int(mvt_list[0].get("position") or 1)

    if parsed.movement_number and 1 <= parsed.movement_number <= len(mvt_list):
        return parsed.movement_number

    mvt_tokens = set(match_tokens(parsed.movement_part or parsed.raw))
    if not mvt_tokens:
        return None
    best_pos: Optional[int] = None
    best_overlap = 0.0
    for mvt in mvt_list:
        pos = int(mvt.get("position") or 0)
        label_tokens = set(match_tokens(mvt.get("title") or "")) - {"allegro", "andante", "adagio", "presto"}
        all_tokens = set(match_tokens(mvt.get("title") or ""))
        if not all_tokens:
            continue
        shared = mvt_tokens & all_tokens
        if not shared:
            continue
        # Weight non-generic tempo tokens higher
        score = len(shared) / max(len(all_tokens), 1)
        if label_tokens and (mvt_tokens & label_tokens):
            score += 0.3
        if score > best_overlap and score >= 0.45:
            best_overlap = score
            best_pos = pos
    return best_pos


def score_track_for_work(
    track: dict[str, Any],
    work: dict[str, Any],
    composer: dict[str, Any],
) -> dict[str, Any]:
    """Score whether a Deezer or local track belongs to ``work`` by ``composer``."""
    composer_name = str(composer.get("name") or composer.get("complete_name") or "")
    surname = _composer_surname(composer_name)
    title = str(track.get("title") or "")
    album_title = str(track.get("album_title") or (track.get("album") or {}).get("title") or "")
    artist_name = str(
        track.get("artist_name")
        or (track.get("artist") or {}).get("name")
        or track.get("artist")
        or ""
    )
    contributors = [
        str(c.get("name") if isinstance(c, dict) else c)
        for c in (track.get("contributors") or [])
    ]
    haystack_text = " ".join(part for part in [title, album_title, artist_name, *contributors] if part)
    haystack_folded = fold_text(haystack_text)
    haystack_tokens = set(match_tokens(haystack_text))

    parsed_track = parse_track_title(title, composer_name)
    track_query = parse_classical_query(f"{title} {album_title}")
    work_title = str(work.get("title") or work.get("title_en") or work.get("title_original") or "")
    work_query = parse_classical_query(
        " ".join(
            part for part in (
                work_title,
                str(work.get("title_original") or ""),
                str(work.get("catalogue_number") or ""),
                str(work.get("key") or ""),
                str(work.get("nickname") or ""),
            )
            if part
        )
    )

    evidence: list[str] = []

    # 1. Hard rejection on conflicting catalogue number in the same system,
    # or mutually exclusive composer-specific catalogue systems (e.g. Hob. vs S.).
    work_cats = {ref.canonical for ref in work_query.catalogue_refs}
    work_cat_by_sys: dict[str, set[str]] = {}
    for ref in work_query.catalogue_refs:
        work_cat_by_sys.setdefault(ref.system, set()).add(ref.canonical)
    track_cats = parsed_track.parsed_work.catalogue_refs or track_query.catalogue_refs
    non_generic_work_sys = set(work_cat_by_sys) - {"op", "woo"}
    non_generic_track_sys = {r.system for r in track_cats} - {"op", "woo"}
    if non_generic_work_sys and non_generic_track_sys and not (non_generic_work_sys & non_generic_track_sys):
        return {
            "matched": False,
            "score": 0.0,
            "movement_index": None,
            "evidence": [f"catalogue_system_conflict:{sorted(non_generic_track_sys)}!={sorted(non_generic_work_sys)}"],
        }
    cat_matched = False
    for ref in track_cats:
        if ref.canonical in work_cats:
            cat_matched = True
            evidence.append(f"catalogue_match:{ref.canonical}")
        elif ref.system in work_cat_by_sys:
            # Allow parent `op:27` to match `op:27:2` only if the track omits the subnumber
            # and doesn't name a conflicting subnumber.
            if any(wc.startswith(ref.base + ":") for wc in work_cat_by_sys[ref.system]) and ref.canonical == ref.base:
                evidence.append(f"catalogue_base:{ref.base}")
            elif any(ref.canonical.startswith(wc + ":") for wc in work_cat_by_sys[ref.system]):
                cat_matched = True
                evidence.append(f"catalogue_sub:{ref.canonical}")
            else:
                return {
                    "matched": False,
                    "score": 0.0,
                    "movement_index": None,
                    "evidence": [f"catalogue_conflict:{ref.canonical}"],
                }

    # 2. Hard rejection on conflicting work ordinal (e.g., Symphony No. 6 vs No. 5).
    work_ordinals = set(work_query.ordinals)
    track_ordinals = set(parsed_track.parsed_work.ordinals)
    ordinal_matched = False
    if work_ordinals and track_ordinals:
        if work_ordinals & track_ordinals:
            ordinal_matched = True
            evidence.append(f"ordinal_match:{sorted(work_ordinals & track_ordinals)[0]}")
        else:
            return {
                "matched": False,
                "score": 0.0,
                "movement_index": None,
                "evidence": [f"ordinal_conflict:{sorted(track_ordinals)}!={sorted(work_ordinals)}"],
            }

    # 3. Composer verification: reject when track title explicitly prefixes a
    # different composer (`Haydn: Trumpet Concerto...` on a shared coupling album),
    # while never mistaking a `<Work Title>: <Movement>` prefix (`L'Amour de loin: Act I`)
    # for a foreign composer.
    clean_title_for_pref = collapse_text(title)
    raw_prefix_match = _COMPOSER_PREFIX_RE.match(clean_title_for_pref)
    if raw_prefix_match and surname:
        raw_pref = collapse_text(raw_prefix_match.group(1))
        pref_tokens = set(match_tokens(raw_pref))
        work_hint_tokens = set(work_query.free_tokens) | set(work_query.nicknames)
        if (
            raw_prefix_match.group(2).find(":") != -1
            and not extract_forms(raw_pref)
            and not extract_catalogue_numbers(raw_pref)
            and 1 <= len(match_tokens(raw_pref)) <= 3
            and not (pref_tokens & work_hint_tokens)
            and surname not in pref_tokens
            and surname not in fold_text(raw_pref)
        ):
            return {
                "matched": False,
                "score": 0.0,
                "movement_index": None,
                "evidence": [f"composer_prefix_conflict:{raw_pref}!={surname}"],
            }

    composer_present = bool(surname and (surname in haystack_tokens or surname in haystack_folded))
    if composer_present:
        evidence.append(f"composer:{surname}")

    # 4. Forms, keys, nicknames, and work title overlap.
    score = 0.0
    if cat_matched:
        score += 0.55
    if ordinal_matched:
        score += 0.25
    if composer_present:
        score += 0.20

    shared_forms = set(work_query.forms) & set(parsed_track.parsed_work.forms or track_query.forms)
    if shared_forms:
        score += 0.20
        evidence.append(f"form:{','.join(sorted(shared_forms))}")
    elif work_query.forms and track_query.forms and not (set(work_query.forms) & set(track_query.forms)):
        # Conflicting form (e.g. Concerto vs Symphony) without matching catalogue.
        if not cat_matched:
            return {
                "matched": False,
                "score": 0.0,
                "movement_index": None,
                "evidence": ["form_conflict"],
            }

    if work_query.key and track_query.key:
        if work_query.key == track_query.key:
            score += 0.15
            evidence.append(f"key_match:{work_query.key}")
        elif not cat_matched:
            score -= 0.15

    shared_nicknames = set(work_query.nicknames) & set(track_query.nicknames)
    if shared_nicknames:
        score += 0.30
        evidence.append(f"nickname:{','.join(sorted(shared_nicknames))}")

    # Title token overlap (excluding form/stop words)
    title_tokens = set(match_tokens(parsed_track.work_part or title))
    work_tokens = set(work_query.free_tokens)
    if work_tokens:
        overlap = len(work_tokens & title_tokens) / len(work_tokens)
        if overlap > 0:
            score += 0.35 * overlap
            evidence.append(f"title_overlap:{overlap:.2f}")

    # Require minimum positive evidence and prevent matching random titles without
    # either catalogue match, nickname match, or form+composer/title overlap.
    matched = score >= 0.55 and (cat_matched or bool(shared_nicknames) or composer_present or score >= 0.70)
    if not matched:
        return {
            "matched": False,
            "score": round(score, 4),
            "movement_index": None,
            "evidence": evidence or ["insufficient_evidence"],
        }

    mvt_index = _match_movement_index(parsed_track, work.get("movements") or [])
    if mvt_index is not None:
        evidence.append(f"movement:{mvt_index}")
    return {
        "matched": True,
        "score": round(min(1.0, score), 4),
        "movement_index": mvt_index,
        "evidence": evidence,
    }
