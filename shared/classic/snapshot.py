"""The catalogue Soundsible Classic starts from: Open Opus merged with the curated layer.

`scripts/build_classic_catalogue.py` writes the Open Opus snapshot
(`data/openopus.json.gz`, CC0). `build_catalogue_seed()` turns it into catalogue
rows and merges the curated entries of `seed_data.py` into them:

- a curated composer replaces the Open Opus composer with the same complete
  name (or the same surname when only one composer has it) and keeps its id;
  the period always comes from Open Opus;
- a curated work replaces the Open Opus work of the same composer whose
  catalogue numbers include all of its own (the key decides between several),
  or else the one with the same folded title;
- curated values win field by field; the "popular" and "recommended" flags are
  the union of both sources.

Bump ``SNAPSHOT_VERSION`` whenever the snapshot or the curated layer changes:
`ClassicCatalogueStore` reseeds a database whose version differs.
"""

from __future__ import annotations

import gzip
import json
import re
from functools import lru_cache
from pathlib import Path
from typing import Any, Optional

from shared.classic.parser import extract_catalogue_numbers, extract_key_signature
from shared.classic.seed_data import EPOCHS, GENRES, SEED_COMPOSERS, SEED_WORKS
from shared.text_utils import collapse_text, fold_text

SNAPSHOT_VERSION = "4"
SNAPSHOT_PATH = Path(__file__).resolve().parent / "data" / "openopus.json.gz"

_SLUG_RE = re.compile(r"[^a-z0-9]+")
_TRAILING_NUMBERED_PARTS_RE = re.compile(r"(?:,\s*[^,]*\d[^,]*)+$")
_CATALOGUE_RANGE_RE = re.compile(r"\d\s*[-–]\s*\d")
_NUMBER_RE = re.compile(r"\bnos?\.?\s*(\d+)", re.IGNORECASE)
_LOWER_NUMBER_RE = re.compile(r"\b(nos?|op)\.(?=\s*(?:\d|posth))")
_SPELLED_KEY_RE = re.compile(r"\b([A-G]) (flat|sharp)\b")
_QUOTED_NICKNAME_SUFFIX_RE = re.compile(r",\s*[\"“]([^\"”]{3,40})[\"”]\s*$")
_QUOTED_NICKNAME_RE = re.compile(r"[\"“‘']([^\"”’']{3,40})[\"”’']\s*$")
# Open Opus glues catalogue numbers to their system ("BWV.1007", "K.331").
# Catalogues named by an acronym are written without a dot (BWV 1007), the
# others keep the abbreviation's dot and take a space (K. 331, Hob. XVI:52).
_ACRONYM_CATALOGUE_RE = re.compile(r"\b(BWV|HWV|RV|TWV|BB)\.\s*(?=\d)")
_ABBREVIATED_CATALOGUE_RE = re.compile(r"\b(K|KV|D|H|L|Z|Sz|Wq|Anh|M|G|P|T|J|S|op|Op)\.(?=\d)|\b(Hob)\.(?=[IVXL]|\d)")


def slugify(value: object) -> str:
    return _SLUG_RE.sub("-", fold_text(value)).strip("-")


def catalogue_keys(*texts: object) -> list[str]:
    """Canonical catalogue references found in ``texts`` (``op:67``, ``bwv:1048``)."""
    keys: list[str] = []
    for text in texts:
        for ref in extract_catalogue_numbers(text):
            if ref.canonical not in keys:
                keys.append(ref.canonical)
    return keys


@lru_cache(maxsize=1)
def load_openopus_snapshot(path: Optional[Path] = None) -> dict[str, Any]:
    target = path or SNAPSHOT_PATH
    if not target.is_file():
        return {"composers": []}
    with gzip.open(target, "rt", encoding="utf-8") as fh:
        payload = json.load(fh)
    return payload if isinstance(payload, dict) else {"composers": []}


def _nickname_from_title(title: str) -> Optional[str]:
    match = _QUOTED_NICKNAME_RE.search(title)
    return collapse_text(match.group(1)) if match else None


def tidy_catalogue_numbers(text: str) -> str:
    """``Toccata and Fugue in D minor, BWV.565`` → ``…, BWV 565``; ``K.331`` → ``K. 331``."""
    text = _ACRONYM_CATALOGUE_RE.sub(r"\1 ", text)
    return _ABBREVIATED_CATALOGUE_RE.sub(lambda m: f"{m.group(1) or m.group(2)}. ", text)


def tidy_title(text: str) -> str:
    """An Open Opus title written like the curated ones.

    ``Piano Sonata no. 21 in C major, op. 53, "Waldstein"`` →
    ``Piano Sonata No. 21 in C major, Op. 53 (Waldstein)``; ``B flat`` → ``B-flat``.
    """
    text = tidy_catalogue_numbers(text)
    text = _LOWER_NUMBER_RE.sub(lambda m: f"{m.group(1).capitalize()}.", text)
    text = _SPELLED_KEY_RE.sub(r"\1-\2", text)
    return _QUOTED_NICKNAME_SUFFIX_RE.sub(r" (\1)", text)


def _openopus_work(raw: dict[str, Any], composer_id: str) -> dict[str, Any]:
    raw_title = collapse_text(raw.get("title") or "")
    title = tidy_title(raw_title)
    refs = extract_catalogue_numbers(title)
    genre = collapse_text(raw.get("genre") or "")
    return {
        "id": f"work:oo-{raw['id']}",
        "openopus_id": str(raw["id"]),
        "composer_id": composer_id,
        "title": title,
        "title_original": title,
        "titles": {"en": title},
        "catalogue_number": refs[0].raw if refs else None,
        "key": extract_key_signature(title),
        "genre": genre if genre in GENRES else None,
        "nickname": _nickname_from_title(raw_title),
        "instrumentation": collapse_text(raw.get("subtitle") or "") or None,
        "search_terms": collapse_text(raw.get("searchterms") or "") or None,
        "popular": bool(raw.get("popular")),
        "recommended": bool(raw.get("recommended")),
        "movements": [],
    }


def _match_curated_composer(
    oo_composers: list[dict[str, Any]],
    curated: dict[str, Any],
) -> Optional[dict[str, Any]]:
    folded = fold_text(curated.get("name"))
    for oo in oo_composers:
        if fold_text(oo.get("complete_name")) == folded:
            return oo
    surname = fold_text(curated.get("short_name"))
    same_surname = [oo for oo in oo_composers if fold_text(oo.get("name")) == surname]
    return same_surname[0] if len(same_surname) == 1 else None


def _title_fingerprint(title: object) -> str:
    """Folded title without the mode word, so ``in F`` and ``in F major`` compare equal."""
    return " ".join(t for t in fold_text(title).replace(",", " ").split() if t != "major")


def _without_trailing_numbers(title: str) -> str:
    """``Vespro della beata Vergine, SV206`` → ``Vespro della beata Vergine``."""
    return _TRAILING_NUMBERED_PARTS_RE.sub("", title)


def _numbers(title: object) -> set[str]:
    """The ``No.`` numbers in a title: ``op. 8, nos. 5-12`` → ``{"5"}``."""
    return set(_NUMBER_RE.findall(str(title or "")))


def _match_curated_work(candidates: list[dict[str, Any]], curated: dict[str, Any]) -> Optional[dict[str, Any]]:
    """The Open Opus work a curated work replaces, or None.

    In order: the same title or original title (Open Opus may add catalogue
    numbers after a comma); the same catalogue numbers; the curated nickname
    ("The Four Seasons"). A set listed as a range ("BWV.846-869", a whole
    book) never stands for a single work, and a different ``No.`` rules a
    candidate out ("op. 8, nos. 5-12" is not Op. 8 Nos. 1–4).
    """
    title = curated.get("title") or ""
    single = not _CATALOGUE_RANGE_RE.search(title)
    numbers = _numbers(title)
    pool = [
        w for w in candidates
        if not (single and _CATALOGUE_RANGE_RE.search(w["title"]))
        and not (numbers and _numbers(w["title"]) and not numbers & _numbers(w["title"]))
    ]

    def by_name(*names: object) -> Optional[dict[str, Any]]:
        wanted = {_title_fingerprint(name) for name in names if name}
        for w in pool:
            if wanted & {_title_fingerprint(w["title"]), _title_fingerprint(_without_trailing_numbers(w["title"]))}:
                return w
        return None

    match = by_name(title, curated.get("title_original"))
    if match is not None:
        return match
    keys = set(catalogue_keys(title, curated.get("catalogue_number")))
    if keys:
        by_keys = [w for w in pool if keys <= set(catalogue_keys(w["title"]))]
        if len(by_keys) > 1 and curated.get("key"):
            by_keys = [w for w in by_keys if w.get("key") == curated["key"]]
        if len(by_keys) == 1:
            return by_keys[0]
    return by_name(curated.get("nickname"))


def build_catalogue_seed(snapshot: Optional[dict[str, Any]] = None) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    """Composer and work rows for a new catalogue: Open Opus with the curated layer merged in."""
    data = snapshot if snapshot is not None else load_openopus_snapshot()
    oo_composers = [c for c in data.get("composers") or [] if isinstance(c, dict) and c.get("complete_name")]

    curated_by_oo_id: dict[str, dict[str, Any]] = {}
    curated_unmatched: list[dict[str, Any]] = []
    for curated in SEED_COMPOSERS:
        match = _match_curated_composer(oo_composers, curated)
        if match is not None:
            curated_by_oo_id[str(match["id"])] = curated
        else:
            curated_unmatched.append(curated)

    composers: list[dict[str, Any]] = []
    works_by_composer: dict[str, list[dict[str, Any]]] = {}
    for oo in oo_composers:
        curated = curated_by_oo_id.get(str(oo["id"]))
        composer_id = curated["id"] if curated else f"composer:{slugify(oo['complete_name'])}"
        epoch = collapse_text(oo.get("epoch") or "")
        composer = {
            "id": composer_id,
            "openopus_id": str(oo["id"]),
            "name": collapse_text(oo["complete_name"]),
            "short_name": collapse_text(oo.get("name") or oo["complete_name"]),
            "birth_year": oo.get("birth"),
            "death_year": oo.get("death"),
            "portrait_url": oo.get("portrait") or None,
            "popular": bool(oo.get("popular")),
            "recommended": bool(oo.get("recommended")),
        }
        if curated:
            composer.update({k: v for k, v in curated.items() if v not in (None, "", [])})
            composer["popular"] = bool(oo.get("popular") or curated.get("popular"))
            composer["recommended"] = bool(oo.get("recommended") or curated.get("recommended"))
        composer["epoch"] = epoch if epoch in EPOCHS else composer.get("epoch")
        composers.append(composer)
        works_by_composer[composer_id] = [
            _openopus_work(w, composer_id)
            for w in oo.get("works") or []
            if isinstance(w, dict) and w.get("id") and w.get("title")
        ]
    for curated in curated_unmatched:
        composers.append(dict(curated))
        works_by_composer.setdefault(curated["id"], [])

    for curated in SEED_WORKS:
        bucket = works_by_composer.setdefault(curated["composer_id"], [])
        match = _match_curated_work(bucket, curated)
        merged = dict(curated)
        if match is not None:
            bucket.remove(match)
            merged["openopus_id"] = match["openopus_id"]
            merged["popular"] = bool(curated.get("popular") or match["popular"])
            merged["recommended"] = bool(curated.get("recommended") or match["recommended"])
            for field in ("instrumentation", "search_terms", "genre"):
                if not merged.get(field) and match.get(field):
                    merged[field] = match[field]
        merged["movements_source"] = "curated" if merged.get("movements") else None
        bucket.append(merged)

    works = [w for bucket in works_by_composer.values() for w in bucket]
    return composers, works
