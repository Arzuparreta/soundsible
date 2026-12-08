"""Soundsible Classic work catalogue store (`<data_dir>/classic_catalogue.db`) — C5 & Q3."""

from __future__ import annotations

import json
import logging
import re
import sqlite3
import threading
import time
from pathlib import Path
from typing import Any, Iterable, Optional

from shared.classic.parser import (
    extract_catalogue_numbers,
    extract_key_signature,
    parse_classical_query,
)
from shared.classic.seed_data import EPOCHS, GENRES
from shared.classic.snapshot import SNAPSHOT_VERSION, build_catalogue_seed, catalogue_keys
from shared.database import SQLiteFile
from shared.classic import wikidata
from shared.providers import musicbrainz
from shared.runtime import get_data_dir
from shared.text_utils import collapse_text, fold_text, match_tokens

logger = logging.getLogger(__name__)

# Stamped on every audio match the resolver finds on its own. A cached match
# without the current stamp was decided by an earlier matcher and is found
# again; a source the listener chose (a whole-work video, movement by movement,
# "unavailable") stays theirs whatever the version.
AUDIO_MATCH_VERSION = 1
_AUTOMATIC_SOURCES = frozenset({"release_album", "alternate_release", "abstained"})


def audio_match_is_current(payload: dict[str, Any]) -> bool:
    if payload.get("source_kind") not in _AUTOMATIC_SOURCES:
        return True
    return payload.get("match_version") == AUDIO_MATCH_VERSION

CATALOGUE_DB_FILENAME = "classic_catalogue.db"
_MBID_RE = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", re.I)

_STORES_LOCK = threading.Lock()
_STORES: dict[str, "ClassicCatalogueStore"] = {}


def catalogue_db_path() -> Path:
    return get_data_dir() / CATALOGUE_DB_FILENAME


def get_catalogue_store(db_path: Optional[Path | str] = None) -> "ClassicCatalogueStore":
    target = Path(db_path).expanduser().resolve() if db_path is not None else catalogue_db_path().resolve()
    key = str(target)
    with _STORES_LOCK:
        store = _STORES.get(key)
        if store is None:
            store = ClassicCatalogueStore(target)
            _STORES[key] = store
        return store


def close_catalogue_store() -> None:
    with _STORES_LOCK:
        stores = list(_STORES.values())
        _STORES.clear()
    for store in stores:
        store.close()


def select_work_title(
    work: dict[str, Any],
    *,
    lang: str = "en",
    prefer_original: bool = False,
) -> dict[str, str]:
    """Q3 title selection: app language -> English -> original, or original if preferred."""
    titles = work.get("titles") if isinstance(work.get("titles"), dict) else {}
    original = str(work.get("title_original") or work.get("title") or "").strip()
    english = str(titles.get("en") or work.get("title") or original).strip()
    short_lang = (lang or "en").split("-", 1)[0].strip().lower() or "en"

    if prefer_original:
        display = original or english
        return {
            "display_title": display,
            "original_title": original,
            "english_title": english,
            "language_used": "original",
        }

    localized = str(titles.get(short_lang) or "").strip()
    if localized:
        return {
            "display_title": localized,
            "original_title": original,
            "english_title": english,
            "language_used": short_lang,
        }
    if english:
        return {
            "display_title": english,
            "original_title": original,
            "english_title": english,
            "language_used": "en",
        }
    return {
        "display_title": original,
        "original_title": original,
        "english_title": english,
        "language_used": "original",
    }


def _build_search_text(work: dict[str, Any], composer_name: str = "") -> str:
    titles = work.get("titles") if isinstance(work.get("titles"), dict) else {}
    parts = [
        work.get("title"),
        work.get("title_original"),
        work.get("catalogue_number"),
        work.get("key"),
        work.get("genre"),
        work.get("nickname"),
        work.get("instrumentation"),
        work.get("search_terms"),
        composer_name,
        *titles.values(),
    ]
    for mvt in work.get("movements") or []:
        if isinstance(mvt, dict):
            parts.append(mvt.get("title"))
    return fold_text(" ".join(str(p) for p in parts if p))


class ClassicCatalogueStore(SQLiteFile):
    """SQLite store for Classical composers, work trees, performers, and resolution caches."""

    row_factory = sqlite3.Row

    def _prepare(self, conn: sqlite3.Connection) -> None:
        self._init_schema(conn)
        self._ensure_seeded(conn)
        self._forget_stale_identifications(conn)

    def _forget_stale_identifications(self, conn: sqlite3.Connection) -> None:
        """Drop what an older identification derived: interpretations and movements read off releases.

        Both were decided track by track by :mod:`shared.classic.identification`;
        when it changes, they are computed again on the next visit instead of
        keeping a decision the current rules would not make.
        """
        from shared.classic.identification import IDENTIFICATION_VERSION

        row = conn.execute(
            "SELECT value FROM catalogue_meta WHERE key = 'identification_version'"
        ).fetchone()
        if row and row["value"] == str(IDENTIFICATION_VERSION):
            return
        with conn:
            conn.execute("DELETE FROM interpretations_cache")
            conn.execute(
                "UPDATE works SET movements_json = '[]', movements_source = '', updated_at = ? "
                "WHERE movements_source = 'recordings'",
                (time.time(),),
            )
            conn.execute(
                "INSERT OR REPLACE INTO catalogue_meta (key, value) VALUES ('identification_version', ?)",
                (str(IDENTIFICATION_VERSION),),
            )

    def _init_schema(self, conn: sqlite3.Connection) -> None:
        conn.executescript(
            """
            CREATE TABLE IF NOT EXISTS catalogue_meta (
                key TEXT PRIMARY KEY,
                value TEXT
            );
            CREATE TABLE IF NOT EXISTS composers (
                id TEXT PRIMARY KEY,
                mbid TEXT,
                openopus_id TEXT,
                name TEXT NOT NULL,
                short_name TEXT,
                birth_year INTEGER,
                death_year INTEGER,
                epoch TEXT,
                country TEXT,
                portrait_url TEXT,
                description TEXT,
                popular INTEGER NOT NULL DEFAULT 0,
                recommended INTEGER NOT NULL DEFAULT 0,
                aliases_json TEXT NOT NULL DEFAULT '[]',
                updated_at REAL NOT NULL DEFAULT 0
            );
            CREATE INDEX IF NOT EXISTS idx_composers_mbid ON composers(mbid);
            CREATE INDEX IF NOT EXISTS idx_composers_epoch ON composers(epoch);

            CREATE TABLE IF NOT EXISTS works (
                id TEXT PRIMARY KEY,
                mbid TEXT,
                openopus_id TEXT,
                composer_id TEXT NOT NULL,
                title TEXT NOT NULL,
                title_original TEXT,
                titles_json TEXT NOT NULL DEFAULT '{}',
                catalogue_number TEXT,
                key_signature TEXT,
                genre TEXT,
                year INTEGER,
                nickname TEXT,
                instrumentation TEXT,
                popular INTEGER NOT NULL DEFAULT 0,
                recommended INTEGER NOT NULL DEFAULT 0,
                movements_json TEXT NOT NULL DEFAULT '[]',
                search_text TEXT NOT NULL DEFAULT '',
                updated_at REAL NOT NULL DEFAULT 0
            );
            CREATE INDEX IF NOT EXISTS idx_works_composer ON works(composer_id);
            CREATE INDEX IF NOT EXISTS idx_works_mbid ON works(mbid);
            CREATE INDEX IF NOT EXISTS idx_works_genre ON works(genre);

            CREATE TABLE IF NOT EXISTS performers (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                role TEXT NOT NULL DEFAULT 'performer',
                instrument TEXT,
                metadata_json TEXT NOT NULL DEFAULT '{}',
                updated_at REAL NOT NULL DEFAULT 0
            );
            CREATE INDEX IF NOT EXISTS idx_performers_name ON performers(name);

            CREATE TABLE IF NOT EXISTS interpretations_cache (
                work_id TEXT PRIMARY KEY,
                payload_json TEXT NOT NULL,
                fetched_at REAL NOT NULL
            );

            CREATE TABLE IF NOT EXISTS release_resolution_cache (
                cache_key TEXT PRIMARY KEY,
                recording_id TEXT NOT NULL,
                release_id TEXT,
                work_id TEXT NOT NULL,
                status TEXT NOT NULL,
                payload_json TEXT NOT NULL,
                resolved_at REAL NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_rel_res_rec ON release_resolution_cache(recording_id);
            CREATE INDEX IF NOT EXISTS idx_rel_res_work ON release_resolution_cache(work_id);

            CREATE TABLE IF NOT EXISTS resolution_traces (
                trace_id TEXT PRIMARY KEY,
                kind TEXT NOT NULL,
                work_id TEXT,
                recording_id TEXT,
                outcome TEXT NOT NULL,
                reason TEXT,
                payload_json TEXT NOT NULL,
                created_at REAL NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_traces_work ON resolution_traces(work_id, created_at DESC);
            CREATE INDEX IF NOT EXISTS idx_traces_rec ON resolution_traces(recording_id, created_at DESC);
            """
        )
        conn.commit()

    def _migrate_schema(self, conn: sqlite3.Connection) -> None:
        columns = {row[1] for row in conn.execute("PRAGMA table_info(works)").fetchall()}
        for name in ("catalogue_keys", "movements_source"):
            if name not in columns:
                conn.execute(f"ALTER TABLE works ADD COLUMN {name} TEXT NOT NULL DEFAULT ''")
        conn.commit()

    def _ensure_seeded(self, conn: sqlite3.Connection) -> None:
        self._migrate_schema(conn)
        row = conn.execute(
            "SELECT value FROM catalogue_meta WHERE key = 'seed_version'"
        ).fetchone()
        if row and row["value"] == SNAPSHOT_VERSION:
            return
        composers, works = build_catalogue_seed()
        now = time.time()
        composer_names = {c["id"]: c["name"] for c in composers}
        with conn:
            # Rows of the retired `hydrate_openopus` import duplicated curated composers.
            conn.execute("DELETE FROM works WHERE id LIKE 'oo:%' OR composer_id LIKE 'oo:%'")
            conn.execute("DELETE FROM composers WHERE id LIKE 'oo:%'")
            conn.executemany(
                """
                INSERT INTO composers (
                    id, mbid, openopus_id, name, short_name, birth_year, death_year,
                    epoch, country, portrait_url, description, popular, recommended,
                    aliases_json, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    mbid = COALESCE(excluded.mbid, composers.mbid),
                    openopus_id = excluded.openopus_id,
                    name = excluded.name,
                    short_name = excluded.short_name,
                    birth_year = excluded.birth_year,
                    death_year = excluded.death_year,
                    epoch = excluded.epoch,
                    country = COALESCE(excluded.country, composers.country),
                    portrait_url = COALESCE(excluded.portrait_url, composers.portrait_url),
                    description = COALESCE(excluded.description, composers.description),
                    popular = excluded.popular,
                    recommended = excluded.recommended,
                    aliases_json = excluded.aliases_json,
                    updated_at = excluded.updated_at
                """,
                [
                    (
                        c["id"],
                        c.get("mbid"),
                        c.get("openopus_id"),
                        c["name"],
                        c.get("short_name") or c["name"],
                        c.get("birth_year"),
                        c.get("death_year"),
                        c.get("epoch"),
                        c.get("country"),
                        c.get("portrait_url"),
                        c.get("description"),
                        1 if c.get("popular") else 0,
                        1 if c.get("recommended") else 0,
                        json.dumps(c.get("aliases") or [], ensure_ascii=False),
                        now,
                    )
                    for c in composers
                ],
            )
            conn.executemany(
                """
                INSERT INTO works (
                    id, mbid, openopus_id, composer_id, title, title_original,
                    titles_json, catalogue_number, key_signature, genre, year,
                    nickname, instrumentation, popular, recommended, movements_json,
                    movements_source, catalogue_keys, search_text, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    mbid = COALESCE(excluded.mbid, works.mbid),
                    openopus_id = excluded.openopus_id,
                    composer_id = excluded.composer_id,
                    title = excluded.title,
                    title_original = excluded.title_original,
                    titles_json = excluded.titles_json,
                    catalogue_number = excluded.catalogue_number,
                    key_signature = excluded.key_signature,
                    genre = excluded.genre,
                    year = COALESCE(excluded.year, works.year),
                    nickname = excluded.nickname,
                    instrumentation = excluded.instrumentation,
                    popular = excluded.popular,
                    recommended = excluded.recommended,
                    movements_json = CASE
                        WHEN json_array_length(excluded.movements_json) > 0 THEN excluded.movements_json
                        ELSE works.movements_json
                    END,
                    movements_source = CASE
                        WHEN json_array_length(excluded.movements_json) > 0 THEN excluded.movements_source
                        ELSE works.movements_source
                    END,
                    catalogue_keys = excluded.catalogue_keys,
                    search_text = excluded.search_text,
                    updated_at = excluded.updated_at
                """,
                [self._work_params(w, composer_names.get(w["composer_id"], ""), now) for w in works],
            )
            conn.execute(
                "INSERT OR REPLACE INTO catalogue_meta (key, value) VALUES ('seed_version', ?)",
                (SNAPSHOT_VERSION,),
            )

    @staticmethod
    def _work_params(work: dict[str, Any], composer_name: str, now: float) -> tuple[Any, ...]:
        movements = work.get("movements") or []
        return (
            str(work["id"]),
            work.get("mbid"),
            work.get("openopus_id"),
            work["composer_id"],
            work["title"],
            work.get("title_original") or work["title"],
            json.dumps(work.get("titles") or {"en": work["title"]}, ensure_ascii=False),
            work.get("catalogue_number"),
            work.get("key"),
            work.get("genre"),
            work.get("year"),
            work.get("nickname"),
            work.get("instrumentation"),
            1 if work.get("popular") else 0,
            1 if work.get("recommended") else 0,
            json.dumps(movements, ensure_ascii=False),
            (work.get("movements_source") or ("curated" if movements else "")) if movements else "",
            " ".join(catalogue_keys(work.get("title"), work.get("title_original"), work.get("catalogue_number"))),
            _build_search_text(work, composer_name),
            now,
        )

    def _row_to_composer(self, row: sqlite3.Row) -> dict[str, Any]:
        return {
            "id": row["id"],
            "mbid": row["mbid"],
            "openopus_id": row["openopus_id"],
            "name": row["name"],
            "short_name": row["short_name"] or row["name"],
            "birth_year": row["birth_year"],
            "death_year": row["death_year"],
            "epoch": row["epoch"],
            "country": row["country"],
            "portrait_url": row["portrait_url"],
            "description": row["description"],
            "popular": bool(row["popular"]),
            "recommended": bool(row["recommended"]),
            "aliases": json.loads(row["aliases_json"] or "[]"),
        }

    def _row_to_work(
        self,
        row: sqlite3.Row,
        *,
        lang: str = "en",
        prefer_original: bool = False,
        composer: Optional[dict[str, Any]] = None,
    ) -> dict[str, Any]:
        titles = json.loads(row["titles_json"] or "{}")
        movements = json.loads(row["movements_json"] or "[]")
        work: dict[str, Any] = {
            "id": row["id"],
            "mbid": row["mbid"],
            "openopus_id": row["openopus_id"],
            "composer_id": row["composer_id"],
            "title": row["title"],
            "title_original": row["title_original"] or row["title"],
            "titles": titles,
            "catalogue_number": row["catalogue_number"],
            "key": row["key_signature"],
            "genre": row["genre"],
            "year": row["year"],
            "nickname": row["nickname"],
            "instrumentation": row["instrumentation"],
            "popular": bool(row["popular"]),
            "recommended": bool(row["recommended"]),
            "movements": movements,
            "movement_count": len(movements),
            "movements_source": row["movements_source"] or None,
        }
        localized = select_work_title(work, lang=lang, prefer_original=prefer_original)
        work.update(localized)
        if composer is not None:
            work["composer"] = composer
        return work

    def row_to_work(self, row: sqlite3.Row) -> dict[str, Any]:
        """A work row as a work, without its composer."""
        return self._row_to_work(row)

    def all_composers(self) -> list[dict[str, Any]]:
        with self._get_connection() as conn:
            rows = conn.execute("SELECT * FROM composers").fetchall()
        return [self._row_to_composer(r) for r in rows]

    def catalogue_system_owners(self) -> dict[str, frozenset[str]]:
        """Each catalogue system (``bwv``, ``k``, ``hob``) and the composers whose works it numbers."""
        owners: dict[str, set[str]] = {}
        with self._get_connection() as conn:
            rows = conn.execute("SELECT composer_id, catalogue_keys FROM works WHERE catalogue_keys != ''").fetchall()
        for row in rows:
            for key in str(row["catalogue_keys"]).split():
                owners.setdefault(key.split(":", 1)[0], set()).add(row["composer_id"])
        return {system: frozenset(ids) for system, ids in owners.items()}

    def identification_rows(
        self,
        *,
        composer_ids: Iterable[str] = (),
        title_names: Iterable[str] = (),
        catalogue_keys: Iterable[str] = (),
        phrases: Iterable[str] = (),
        forms: Iterable[str] = (),
        mbid: str = "",
        cap: int = 6000,
    ) -> list[sqlite3.Row]:
        """Every work an identification has to tell apart, unordered.

        Unlike search, popularity never decides which works are considered:
        the works of the composers a track names (and works whose title names
        them), or, with no composer, works sharing its catalogue number,
        nickname or form.
        """
        clauses: list[str] = []
        params: list[Any] = []
        ids = list(composer_ids)
        if ids:
            clauses.append(f"composer_id IN ({','.join('?' for _ in ids)})")
            params += ids
        for name in title_names:
            clauses.append("(LOWER(title) LIKE ? OR LOWER(title_original) LIKE ?)")
            params += [f"%{name}%", f"%{name}%"]
        for key in catalogue_keys:
            clauses.append("((' ' || catalogue_keys || ' ') LIKE ? OR (' ' || catalogue_keys || ' ') LIKE ?)")
            params += [f"% {key} %", f"% {key}:%"]
        for phrase in [*phrases, *forms]:
            clauses.append("search_text LIKE ?")
            params.append(f"%{phrase}%")
        if mbid:
            clauses.append("mbid = ?")
            params.append(mbid)
        if not clauses:
            return []
        with self._get_connection() as conn:
            return conn.execute(
                f"SELECT * FROM works WHERE {' OR '.join(clauses)} LIMIT ?",
                [*params, cap],
            ).fetchall()

    def list_epochs(self) -> list[str]:
        """Periods that have at least one composer, in historical order."""
        with self._get_connection() as conn:
            present = {r[0] for r in conn.execute("SELECT DISTINCT epoch FROM composers").fetchall()}
        return [e for e in EPOCHS if e in present]

    def list_composers(
        self,
        *,
        epoch: Optional[str] = None,
        query: Optional[str] = None,
        popular_only: bool = False,
        recommended_only: bool = False,
        order: str = "featured",
        limit: int = 100,
    ) -> list[dict[str, Any]]:
        """Composers with their number of works.

        ``order`` is ``featured`` (recommended, popular, then name) or
        ``chronological`` (birth year).
        """
        clauses: list[str] = []
        params: list[Any] = []
        if epoch:
            clauses.append("LOWER(c.epoch) = LOWER(?)")
            params.append(epoch.strip())
        if popular_only:
            clauses.append("c.popular = 1")
        if recommended_only:
            clauses.append("c.recommended = 1")
        where = f"WHERE {' AND '.join(clauses)}" if clauses else ""
        order_sql = (
            "c.birth_year IS NULL, c.birth_year ASC, c.name ASC"
            if order == "chronological"
            else "c.recommended DESC, c.popular DESC, c.name ASC"
        )
        sql = (
            "SELECT c.*, (SELECT COUNT(*) FROM works w WHERE w.composer_id = c.id) AS work_count "
            f"FROM composers c {where} ORDER BY {order_sql} LIMIT ?"
        )
        params.append(max(1, min(limit, 500)))
        with self._get_connection() as conn:
            rows = conn.execute(sql, params).fetchall()
        items = [{**self._row_to_composer(r), "work_count": int(r["work_count"] or 0)} for r in rows]
        if query:
            folded_q = fold_text(query)
            items = [
                c for c in items
                if folded_q in fold_text(f"{c['name']} {c['short_name']} {' '.join(c['aliases'])}")
            ]
        return items

    def historical_composer_names(self, died_before: int = 1920) -> frozenset[str]:
        """Folded names of composers who died before ``died_before``: never performers on a recording."""
        with self._get_connection() as conn:
            rows = conn.execute(
                "SELECT name FROM composers WHERE death_year IS NOT NULL AND death_year < ?",
                (died_before,),
            ).fetchall()
        return frozenset(fold_text(r["name"]) for r in rows)

    def _work_where(
        self,
        *,
        composer_id: Optional[str],
        genre: Optional[str],
        epoch: Optional[str],
        popular_only: bool,
        recommended_only: bool,
        essential_only: bool,
        query: Optional[str],
    ) -> tuple[str, list[Any]]:
        clauses: list[str] = []
        params: list[Any] = []
        if composer_id:
            clauses.append("w.composer_id = ?")
            params.append(composer_id)
        if genre:
            clauses.append("LOWER(w.genre) = LOWER(?)")
            params.append(genre.strip())
        if epoch:
            clauses.append("LOWER(c.epoch) = LOWER(?)")
            params.append(epoch.strip())
        if popular_only:
            clauses.append("w.popular = 1")
        if recommended_only:
            clauses.append("w.recommended = 1")
        if essential_only:
            clauses.append("(w.popular = 1 OR w.recommended = 1)")
        for token in match_tokens(query or "")[:6]:
            clauses.append("w.search_text LIKE ?")
            params.append(f"%{token}%")
        return (f"WHERE {' AND '.join(clauses)}" if clauses else ""), params

    def list_works(
        self,
        *,
        composer_id: Optional[str] = None,
        genre: Optional[str] = None,
        epoch: Optional[str] = None,
        popular_only: bool = False,
        recommended_only: bool = False,
        essential_only: bool = False,
        query: Optional[str] = None,
        lang: str = "en",
        prefer_original: bool = False,
        limit: int = 100,
        offset: int = 0,
    ) -> list[dict[str, Any]]:
        where, params = self._work_where(
            composer_id=composer_id,
            genre=genre,
            epoch=epoch,
            popular_only=popular_only,
            recommended_only=recommended_only,
            essential_only=essential_only,
            query=query,
        )
        sql = (
            f"SELECT w.*, c.id AS c_id, c.mbid AS c_mbid, c.name AS c_name, "
            f"c.short_name AS c_short, c.birth_year AS c_birth, c.death_year AS c_death, "
            f"c.epoch AS c_epoch, c.portrait_url AS c_portrait "
            f"FROM works w LEFT JOIN composers c ON w.composer_id = c.id "
            f"{where} ORDER BY (w.popular + w.recommended) DESC, w.popular DESC, "
            f"w.year IS NULL, w.year ASC, w.title ASC LIMIT ? OFFSET ?"
        )
        params.extend([max(1, min(limit, 500)), max(0, offset)])
        with self._get_connection() as conn:
            rows = conn.execute(sql, params).fetchall()
        out: list[dict[str, Any]] = []
        for r in rows:
            comp = (
                {
                    "id": r["c_id"],
                    "mbid": r["c_mbid"],
                    "name": r["c_name"],
                    "short_name": r["c_short"] or r["c_name"],
                    "epoch": r["c_epoch"],
                    "birth_year": r["c_birth"],
                    "death_year": r["c_death"],
                    "portrait_url": r["c_portrait"],
                }
                if r["c_id"]
                else None
            )
            out.append(self._row_to_work(r, lang=lang, prefer_original=prefer_original, composer=comp))
        return out

    def count_works(
        self,
        *,
        composer_id: Optional[str] = None,
        genre: Optional[str] = None,
        query: Optional[str] = None,
    ) -> int:
        where, params = self._work_where(
            composer_id=composer_id,
            genre=genre,
            epoch=None,
            popular_only=False,
            recommended_only=False,
            essential_only=False,
            query=query,
        )
        with self._get_connection() as conn:
            row = conn.execute(
                f"SELECT COUNT(*) FROM works w LEFT JOIN composers c ON w.composer_id = c.id {where}",
                params,
            ).fetchone()
        return int(row[0] or 0)

    def genre_counts(self, composer_id: str) -> list[dict[str, Any]]:
        """How many works a composer has in each genre, in the order of ``GENRES``."""
        with self._get_connection() as conn:
            rows = conn.execute(
                "SELECT genre, COUNT(*) AS n FROM works WHERE composer_id = ? GROUP BY genre",
                (composer_id,),
            ).fetchall()
        counts = {r["genre"]: int(r["n"]) for r in rows if r["genre"]}
        return [{"genre": g, "count": counts[g]} for g in GENRES if counts.get(g)]

    def upsert_composer(self, composer: dict[str, Any]) -> dict[str, Any]:
        now = time.time()
        cid = str(composer["id"])
        with self._get_connection() as conn:
            conn.execute(
                """
                INSERT INTO composers (
                    id, mbid, openopus_id, name, short_name, birth_year, death_year,
                    epoch, country, portrait_url, description, popular, recommended,
                    aliases_json, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    mbid = COALESCE(excluded.mbid, composers.mbid),
                    openopus_id = COALESCE(excluded.openopus_id, composers.openopus_id),
                    name = excluded.name,
                    short_name = COALESCE(excluded.short_name, composers.short_name),
                    birth_year = COALESCE(excluded.birth_year, composers.birth_year),
                    death_year = COALESCE(excluded.death_year, composers.death_year),
                    epoch = COALESCE(excluded.epoch, composers.epoch),
                    country = COALESCE(excluded.country, composers.country),
                    portrait_url = COALESCE(excluded.portrait_url, composers.portrait_url),
                    description = COALESCE(excluded.description, composers.description),
                    popular = MAX(composers.popular, excluded.popular),
                    recommended = MAX(composers.recommended, excluded.recommended),
                    updated_at = excluded.updated_at
                """,
                (
                    cid,
                    composer.get("mbid"),
                    composer.get("openopus_id"),
                    composer["name"],
                    composer.get("short_name") or composer["name"],
                    composer.get("birth_year"),
                    composer.get("death_year"),
                    composer.get("epoch") or "Classical",
                    composer.get("country"),
                    composer.get("portrait_url"),
                    composer.get("description"),
                    1 if composer.get("popular") else 0,
                    1 if composer.get("recommended") else 0,
                    json.dumps(composer.get("aliases") or [], ensure_ascii=False),
                    now,
                ),
            )
            row = conn.execute("SELECT * FROM composers WHERE id = ?", (cid,)).fetchone()
        return self._row_to_composer(row)

    def upsert_work(self, work: dict[str, Any], composer_name: str = "") -> dict[str, Any]:
        wid = str(work["id"])
        with self._get_connection() as conn:
            conn.execute(
                """
                INSERT INTO works (
                    id, mbid, openopus_id, composer_id, title, title_original,
                    titles_json, catalogue_number, key_signature, genre, year,
                    nickname, instrumentation, popular, recommended, movements_json,
                    movements_source, catalogue_keys, search_text, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    mbid = COALESCE(excluded.mbid, works.mbid),
                    openopus_id = COALESCE(excluded.openopus_id, works.openopus_id),
                    title = excluded.title,
                    title_original = COALESCE(excluded.title_original, works.title_original),
                    titles_json = excluded.titles_json,
                    catalogue_number = COALESCE(excluded.catalogue_number, works.catalogue_number),
                    key_signature = COALESCE(excluded.key_signature, works.key_signature),
                    genre = COALESCE(excluded.genre, works.genre),
                    year = COALESCE(excluded.year, works.year),
                    nickname = COALESCE(excluded.nickname, works.nickname),
                    instrumentation = COALESCE(excluded.instrumentation, works.instrumentation),
                    popular = MAX(works.popular, excluded.popular),
                    recommended = MAX(works.recommended, excluded.recommended),
                    movements_json = CASE
                        WHEN json_array_length(excluded.movements_json) > 0 THEN excluded.movements_json
                        ELSE works.movements_json
                    END,
                    movements_source = CASE
                        WHEN json_array_length(excluded.movements_json) > 0 THEN excluded.movements_source
                        ELSE works.movements_source
                    END,
                    catalogue_keys = excluded.catalogue_keys,
                    search_text = excluded.search_text,
                    updated_at = excluded.updated_at
                """,
                self._work_params(work, composer_name, time.time()),
            )
            row = conn.execute("SELECT * FROM works WHERE id = ?", (wid,)).fetchone()
        return self._row_to_work(row)

    def set_work_movements(self, work_id: str, movements: list[dict[str, Any]], source: str) -> None:
        """Store a movement tree learned after seeding (MusicBrainz parts or releases)."""
        if not movements:
            return
        with self._get_connection() as conn:
            conn.execute(
                "UPDATE works SET movements_json = ?, movements_source = ?, updated_at = ? WHERE id = ?",
                (json.dumps(movements, ensure_ascii=False), source, time.time(), work_id),
            )

    def get_composer(
        self,
        composer_id: str,
        *,
        lang: str = "en",
        prefer_original: bool = False,
        live_fallback: bool = True,
        enrich_wikidata: bool = False,
        with_works: bool = False,
    ) -> Optional[dict[str, Any]]:
        """A composer; ``with_works`` adds the essential works, genre counts and work count."""
        clean = str(composer_id or "").strip()
        with self._get_connection() as conn:
            row = conn.execute(
                "SELECT * FROM composers WHERE id = ? OR mbid = ? LIMIT 1",
                (clean, clean),
            ).fetchone()
        composer = self._row_to_composer(row) if row else None
        if composer is None and live_fallback:
            mbid = clean.removeprefix("mb:")
            if _MBID_RE.fullmatch(mbid):
                composer = self._ingest_mb_artist_by_mbid(mbid)
        if composer is None:
            return None
        if enrich_wikidata and composer.get("mbid") and not composer.get("portrait_url"):
            wd = wikidata.lookup_composer_portrait_and_description(composer["mbid"], lang=lang)
            if wd:
                composer = self.upsert_composer({**composer, **wd})
        if not with_works:
            return composer
        return {
            **composer,
            "works": self.list_works(
                composer_id=composer["id"],
                essential_only=True,
                lang=lang,
                prefer_original=prefer_original,
                limit=30,
            ),
            "genres": self.genre_counts(composer["id"]),
            "work_count": self.count_works(composer_id=composer["id"]),
        }

    def get_work(
        self,
        work_id: str,
        *,
        lang: str = "en",
        prefer_original: bool = False,
        live_fallback: bool = True,
    ) -> Optional[dict[str, Any]]:
        clean = str(work_id or "").strip()
        with self._get_connection() as conn:
            row = conn.execute(
                "SELECT * FROM works WHERE id = ? OR mbid = ? LIMIT 1",
                (clean, clean),
            ).fetchone()
        if row is not None:
            comp = self.get_composer(row["composer_id"], lang=lang, live_fallback=False)
            return self._row_to_work(row, lang=lang, prefer_original=prefer_original, composer=comp)
        if not live_fallback:
            return None
        mbid = clean.removeprefix("mb:")
        if not _MBID_RE.fullmatch(mbid):
            return None
        mb_work = musicbrainz.get_work(mbid)
        if not mb_work or not mb_work.get("id"):
            return None
        ingested = self._ingest_mb_work(mb_work)
        if not ingested:
            return None
        comp = self.get_composer(ingested["composer_id"], lang=lang, live_fallback=False)
        return {**ingested, **select_work_title(ingested, lang=lang, prefer_original=prefer_original), "composer": comp}

    def _ingest_mb_artist_by_mbid(self, mbid: str) -> Optional[dict[str, Any]]:
        data = musicbrainz.get_artist_works(mbid, limit=50)
        works = data.get("works") if isinstance(data, dict) else None
        if not isinstance(works, list) or not works:
            return None
        comp = self.upsert_composer({
            "id": f"mb:{mbid}",
            "mbid": mbid,
            "name": mbid,
            "epoch": "Classical",
        })
        for w in works:
            self._ingest_mb_work({**w, "_fallback_composer": comp})
        return comp

    def _ingest_mb_work(self, mb_work: dict[str, Any]) -> Optional[dict[str, Any]]:
        mbid = str(mb_work.get("id") or "").strip()
        title = collapse_text(mb_work.get("title") or "")
        if not mbid or not title:
            return None

        relations = mb_work.get("relations") if isinstance(mb_work.get("relations"), list) else []
        composer_data = mb_work.get("_fallback_composer")
        parts: list[tuple[int, dict[str, Any]]] = []
        for rel in relations:
            if not isinstance(rel, dict):
                continue
            target_type = rel.get("target-type")
            rel_type = rel.get("type")
            if target_type == "artist" and rel_type in ("composer", "writer") and isinstance(rel.get("artist"), dict):
                art = rel["artist"]
                art_mbid = str(art.get("id") or "").strip()
                art_name = collapse_text(art.get("name") or "")
                if art_mbid and art_name:
                    composer_data = self.upsert_composer({
                        "id": f"mb:{art_mbid}",
                        "mbid": art_mbid,
                        "name": art_name,
                        "short_name": art_name.split()[-1],
                        "epoch": "Classical",
                    })
            elif (
                target_type == "work"
                and rel_type == "parts"
                and rel.get("direction") in (None, "forward")
                and isinstance(rel.get("work"), dict)
            ):
                child = rel["work"]
                order = int(rel.get("ordering-key") or (len(parts) + 1))
                child_title = collapse_text(child.get("title") or "")
                if child_title:
                    parts.append((order, {
                        "position": order,
                        "mbid": child.get("id"),
                        "title": child_title,
                        "titles": {"en": child_title},
                        "attacca_next": False,
                    }))

        if composer_data is None:
            composer_data = self.upsert_composer({
                "id": "composer:unknown",
                "name": "Unknown Composer",
                "short_name": "Unknown",
                "epoch": "Classical",
            })

        parts.sort(key=lambda item: item[0])
        movements = []
        for idx, (_, mvt) in enumerate(parts, start=1):
            mvt["position"] = idx
            movements.append(mvt)

        titles: dict[str, str] = {"en": title}
        for alias in mb_work.get("aliases") or []:
            if not isinstance(alias, dict):
                continue
            loc = str(alias.get("locale") or "").split("_", 1)[0].strip().lower()
            alias_name = collapse_text(alias.get("name") or "")
            if loc and alias_name and loc not in titles:
                titles[loc] = alias_name

        key_sig = None
        for attr in mb_work.get("attributes") or []:
            if isinstance(attr, dict) and str(attr.get("type") or "").lower() == "key":
                key_sig = collapse_text(attr.get("value") or "") or None
        if not key_sig:
            key_sig = extract_key_signature(title)

        cats = extract_catalogue_numbers(title)
        cat_num = cats[0].raw if cats else None
        parsed = parse_classical_query(title)
        genre = parsed.forms[0] if parsed.forms else (mb_work.get("type") or "classical").lower()

        return self.upsert_work(
            {
                "id": f"mb:{mbid}",
                "mbid": mbid,
                "composer_id": composer_data["id"],
                "title": titles.get("en") or title,
                "title_original": title,
                "titles": titles,
                "catalogue_number": cat_num,
                "key": key_sig,
                "genre": genre,
                # No parts in MusicBrainz: the releases decide (interpretations.infer_movements_from_releases).
                "movements": movements,
                "movements_source": "musicbrainz" if movements else None,
            },
            composer_name=composer_data["name"],
        )

    @staticmethod
    def _search_candidates(conn: sqlite3.Connection, parsed: Any, cap: int = 600) -> list[sqlite3.Row]:
        """Works worth scoring for ``parsed``: catalogue-number hits, then works
        whose search text holds every word of the query, then (when those are
        few) works holding any of its longer words. Scoring 25,000 works one by
        one took seconds; this keeps a search to a few hundred rows."""
        seen: set[str] = set()
        rows: list[sqlite3.Row] = []

        def take(sql: str, params: list[Any]) -> None:
            for row in conn.execute(sql, [*params, cap]).fetchall():
                if row["id"] not in seen and len(rows) < cap:
                    seen.add(row["id"])
                    rows.append(row)

        order = "ORDER BY (popular + recommended) DESC, popular DESC LIMIT ?"
        for ref in parsed.catalogue_refs:
            take(
                f"SELECT * FROM works WHERE (' ' || catalogue_keys || ' ') LIKE ? "
                f"OR (' ' || catalogue_keys || ' ') LIKE ? {order}",
                [f"% {ref.canonical} %", f"% {ref.canonical}:%"],
            )
        words = [t for t in parsed.free_tokens if len(t) > 1] or [t for t in parsed.tokens if len(t) > 2]
        if words:
            take(
                f"SELECT * FROM works WHERE {' AND '.join('search_text LIKE ?' for _ in words)} {order}",
                [f"%{w}%" for w in words],
            )
            longer = [w for w in words if len(w) >= 4]
            if len(rows) < 40 and len(longer) > 1:
                take(
                    f"SELECT * FROM works WHERE {' OR '.join('search_text LIKE ?' for _ in longer)} {order}",
                    [f"%{w}%" for w in longer],
                )
        return rows

    def search_catalogue(
        self,
        query: str,
        *,
        lang: str = "en",
        prefer_original: bool = False,
        live_musicbrainz: bool = False,
        limit: int = 30,
    ) -> dict[str, Any]:
        parsed = parse_classical_query(query)
        if not parsed.raw:
            return {"query": "", "parsed": parsed.to_dict(), "composers": [], "works": [], "performers": []}

        if live_musicbrainz:
            try:
                for mb_w in musicbrainz.search_works(parsed.raw, limit=8):
                    mbid = str(mb_w.get("id") or "")
                    if not mbid:
                        continue
                    full = musicbrainz.get_work(mbid)
                    self._ingest_mb_work(full if full.get("id") else mb_w)
            except Exception as exc:
                logger.debug("Live MusicBrainz search skipped for %r: %s", parsed.raw, exc)

        with self._get_connection() as conn:
            composer_rows = conn.execute("SELECT * FROM composers").fetchall()
            work_rows = self._search_candidates(conn, parsed)
            perf_rows = conn.execute("SELECT * FROM performers").fetchall()

        composer_map = {r["id"]: self._row_to_composer(r) for r in composer_rows}

        scored_composers: list[tuple[float, dict[str, Any]]] = []
        for comp in composer_map.values():
            hay = fold_text(f"{comp['name']} {comp['short_name']} {comp['epoch']} {' '.join(comp['aliases'])}")
            score = 0.0
            if parsed.folded in hay:
                score += 1.0
            comp_tokens = set(match_tokens(hay))
            if parsed.free_tokens:
                overlap = len(set(parsed.free_tokens) & comp_tokens)
                if overlap:
                    score += overlap / len(parsed.free_tokens)
            if score >= 0.45:
                scored_composers.append((score, comp))
        scored_composers.sort(key=lambda pair: (-pair[0], not pair[1]["recommended"], pair[1]["name"]))

        query_cats = {ref.canonical for ref in parsed.catalogue_refs}
        query_cat_bases = {ref.base for ref in parsed.catalogue_refs}
        scored_works: list[tuple[float, dict[str, Any]]] = []
        for row in work_rows:
            comp = composer_map.get(row["composer_id"])
            work = self._row_to_work(row, lang=lang, prefer_original=prefer_original, composer=comp)
            search_text = row["search_text"] or _build_search_text(work, comp["name"] if comp else "")
            work_parsed = parse_classical_query(
                f"{work['title']} {work['title_original']} {work.get('catalogue_number') or ''} {work.get('nickname') or ''}"
            )
            work_cats = {ref.canonical for ref in work_parsed.catalogue_refs}
            work_cat_bases = {ref.base for ref in work_parsed.catalogue_refs}

            score = 0.0
            if query_cats and (query_cats & work_cats):
                score += 1.4
            elif query_cat_bases and (query_cat_bases & work_cat_bases):
                score += 0.9
            if parsed.key and work.get("key") and parsed.key == work["key"]:
                score += 0.45
            if parsed.ordinals and (set(parsed.ordinals) & set(work_parsed.ordinals)):
                score += 0.45
            if parsed.forms and (set(parsed.forms) & set(work_parsed.forms)):
                score += 0.35
            if parsed.nicknames and (set(parsed.nicknames) & set(work_parsed.nicknames)):
                score += 0.8
            if parsed.folded in search_text:
                score += 0.7
            if parsed.free_tokens:
                text_tokens = set(match_tokens(search_text))
                overlap = len(set(parsed.free_tokens) & text_tokens) / len(parsed.free_tokens)
                score += overlap * 0.75
            if score >= 0.55:
                scored_works.append((score, work))

        scored_works.sort(
            key=lambda pair: (
                -pair[0],
                not pair[1]["recommended"],
                not pair[1]["popular"],
                pair[1]["display_title"],
            )
        )

        scored_performers: list[tuple[float, dict[str, Any]]] = []
        for row in perf_rows:
            perf = self._row_to_performer(row)
            folded_name = fold_text(perf["name"])
            score = 0.0
            if parsed.folded in folded_name:
                score += 1.0
            elif parsed.free_tokens:
                overlap = len(set(parsed.free_tokens) & set(match_tokens(folded_name))) / len(parsed.free_tokens)
                score += overlap
            if score >= 0.5:
                scored_performers.append((score, perf))
        scored_performers.sort(key=lambda pair: (-pair[0], pair[1]["name"]))

        return {
            "query": parsed.raw,
            "parsed": parsed.to_dict(),
            "composers": [c for _, c in scored_composers[:limit]],
            "works": [w for _, w in scored_works[:limit]],
            "performers": [p for _, p in scored_performers[:limit]],
        }

    def _row_to_performer(self, row: sqlite3.Row) -> dict[str, Any]:
        meta = json.loads(row["metadata_json"] or "{}")
        return {
            "id": row["id"],
            "name": row["name"],
            "role": row["role"],
            "instrument": row["instrument"],
            **meta,
        }

    def upsert_performer(self, performer: dict[str, Any]) -> dict[str, Any]:
        pid = str(performer["id"])
        meta = {
            k: v for k, v in performer.items()
            if k not in {"id", "name", "role", "instrument"}
        }
        with self._get_connection() as conn:
            conn.execute(
                """
                INSERT INTO performers (id, name, role, instrument, metadata_json, updated_at)
                VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    name = excluded.name,
                    role = COALESCE(excluded.role, performers.role),
                    instrument = COALESCE(excluded.instrument, performers.instrument),
                    metadata_json = excluded.metadata_json,
                    updated_at = excluded.updated_at
                """,
                (
                    pid,
                    performer["name"],
                    performer.get("role") or "performer",
                    performer.get("instrument"),
                    json.dumps(meta, ensure_ascii=False),
                    time.time(),
                ),
            )
            row = conn.execute("SELECT * FROM performers WHERE id = ?", (pid,)).fetchone()
        return self._row_to_performer(row)

    def get_performer(self, performer_id: str) -> Optional[dict[str, Any]]:
        with self._get_connection() as conn:
            row = conn.execute(
                "SELECT * FROM performers WHERE id = ? LIMIT 1",
                (performer_id,),
            ).fetchone()
            if row is None:
                return None
            perf = self._row_to_performer(row)
            caches = conn.execute("SELECT work_id, payload_json FROM interpretations_cache").fetchall()
        appearances: list[dict[str, Any]] = []
        target_name = fold_text(perf["name"])
        for cache_row in caches:
            try:
                payload = json.loads(cache_row["payload_json"])
            except ValueError:
                continue
            for rec in payload.get("recordings") or []:
                perfs = rec.get("performers") or []
                if any(p.get("id") == performer_id or fold_text(p.get("name")) == target_name for p in perfs):
                    appearances.append({
                        "work_id": cache_row["work_id"],
                        "recording": rec,
                    })
        return {**perf, "appearances": appearances}

    def get_cached_interpretations(self, work_id: str, *, max_age_sec: float = 86400.0) -> Optional[dict[str, Any]]:
        with self._get_connection() as conn:
            row = conn.execute(
                "SELECT payload_json, fetched_at FROM interpretations_cache WHERE work_id = ?",
                (work_id,),
            ).fetchone()
        if not row:
            return None
        if time.time() - float(row["fetched_at"]) > max_age_sec:
            return None
        try:
            return json.loads(row["payload_json"])
        except ValueError:
            return None

    def set_cached_interpretations(self, work_id: str, payload: dict[str, Any]) -> None:
        with self._get_connection() as conn:
            conn.execute(
                """
                INSERT OR REPLACE INTO interpretations_cache (work_id, payload_json, fetched_at)
                VALUES (?, ?, ?)
                """,
                (work_id, json.dumps(payload, ensure_ascii=False), time.time()),
            )

    def find_cached_recording(self, recording_id: str) -> Optional[tuple[str, dict[str, Any]]]:
        with self._get_connection() as conn:
            rows = conn.execute("SELECT work_id, payload_json FROM interpretations_cache").fetchall()
        for row in rows:
            try:
                payload = json.loads(row["payload_json"])
            except ValueError:
                continue
            for rec in payload.get("recordings") or []:
                if rec.get("id") == recording_id:
                    return str(row["work_id"]), rec
        return None

    def get_release_resolution(self, recording_id: str, release_id: Optional[str] = None) -> Optional[dict[str, Any]]:
        key = f"{recording_id}:{release_id or 'primary'}"
        with self._get_connection() as conn:
            row = conn.execute(
                "SELECT payload_json FROM release_resolution_cache WHERE cache_key = ?",
                (key,),
            ).fetchone()
            if row is None and release_id is None:
                row = conn.execute(
                    "SELECT payload_json FROM release_resolution_cache WHERE recording_id = ? ORDER BY resolved_at DESC LIMIT 1",
                    (recording_id,),
                ).fetchone()
        if not row:
            return None
        try:
            payload = json.loads(row["payload_json"])
        except ValueError:
            return None
        return payload if audio_match_is_current(payload) else None

    def get_recording_statuses(self, recording_ids: list[str]) -> dict[str, dict[str, Any]]:
        if not recording_ids:
            return {}
        placeholders = ",".join("?" for _ in recording_ids)
        with self._get_connection() as conn:
            rows = conn.execute(
                f"SELECT recording_id, status, payload_json, resolved_at FROM release_resolution_cache "
                f"WHERE recording_id IN ({placeholders}) ORDER BY resolved_at DESC",
                recording_ids,
            ).fetchall()
        out: dict[str, dict[str, Any]] = {}
        for r in rows:
            rid = r["recording_id"]
            if rid in out:
                continue
            try:
                payload = json.loads(r["payload_json"])
            except ValueError:
                payload = {}
            if not audio_match_is_current(payload):
                continue
            out[rid] = {
                "status": r["status"],
                "source_kind": payload.get("source_kind"),
                "matched_release_id": (payload.get("matched_release") or {}).get("id"),
                "resolved_at": r["resolved_at"],
            }
        return out

    def set_release_resolution(
        self,
        *,
        recording_id: str,
        work_id: str,
        status: str,
        payload: dict[str, Any],
        release_id: Optional[str] = None,
    ) -> None:
        key = f"{recording_id}:{release_id or 'primary'}"
        with self._get_connection() as conn:
            conn.execute(
                """
                INSERT OR REPLACE INTO release_resolution_cache (
                    cache_key, recording_id, release_id, work_id, status, payload_json, resolved_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    key,
                    recording_id,
                    release_id,
                    work_id,
                    status,
                    json.dumps(payload, ensure_ascii=False),
                    time.time(),
                ),
            )

    def save_trace(self, trace: dict[str, Any]) -> None:
        with self._get_connection() as conn:
            conn.execute(
                """
                INSERT OR REPLACE INTO resolution_traces (
                    trace_id, kind, work_id, recording_id, outcome, reason, payload_json, created_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    trace["trace_id"],
                    trace["kind"],
                    trace.get("work_id"),
                    trace.get("recording_id"),
                    trace["outcome"],
                    trace.get("reason") or "",
                    json.dumps(trace, ensure_ascii=False),
                    float(trace.get("timestamp") or time.time()),
                ),
            )
            # Keep bounded SQLite trace history (latest 500 traces).
            conn.execute(
                """
                DELETE FROM resolution_traces WHERE trace_id NOT IN (
                    SELECT trace_id FROM resolution_traces ORDER BY created_at DESC LIMIT 500
                )
                """
            )

    def list_traces(
        self,
        *,
        work_id: Optional[str] = None,
        recording_id: Optional[str] = None,
        limit: int = 50,
    ) -> list[dict[str, Any]]:
        clauses: list[str] = []
        params: list[Any] = []
        if work_id:
            clauses.append("work_id = ?")
            params.append(work_id)
        if recording_id:
            clauses.append("recording_id = ?")
            params.append(recording_id)
        where = f"WHERE {' AND '.join(clauses)}" if clauses else ""
        sql = f"SELECT payload_json FROM resolution_traces {where} ORDER BY created_at DESC LIMIT ?"
        params.append(max(1, min(limit, 200)))
        with self._get_connection() as conn:
            rows = conn.execute(sql, params).fetchall()
        out: list[dict[str, Any]] = []
        for r in rows:
            try:
                out.append(json.loads(r["payload_json"]))
            except ValueError:
                pass
        return out

    def get_trace(self, trace_id: str) -> Optional[dict[str, Any]]:
        with self._get_connection() as conn:
            row = conn.execute(
                "SELECT payload_json FROM resolution_traces WHERE trace_id = ? LIMIT 1",
                (trace_id,),
            ).fetchone()
        if not row:
            return None
        try:
            return json.loads(row["payload_json"])
        except ValueError:
            return None
