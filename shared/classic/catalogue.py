"""Soundsible Classic work catalogue store (`<data_dir>/classic_catalogue.db`) — C5 & Q3."""

from __future__ import annotations

import json
import logging
import re
import sqlite3
import threading
import time
from pathlib import Path
from typing import Any, Optional

from shared.classic.parser import (
    extract_catalogue_numbers,
    extract_key_signature,
    parse_classical_query,
)
from shared.classic.seed_data import EPOCHS, SEED_COMPOSERS, SEED_WORKS
from shared.providers import musicbrainz, openopus, wikidata
from shared.runtime import get_data_dir
from shared.text_utils import collapse_text, fold_text, match_tokens

logger = logging.getLogger(__name__)

CATALOGUE_DB_FILENAME = "classic_catalogue.db"
SEED_VERSION = "1"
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
        composer_name,
        *titles.values(),
    ]
    for mvt in work.get("movements") or []:
        if isinstance(mvt, dict):
            parts.append(mvt.get("title"))
    return fold_text(" ".join(str(p) for p in parts if p))


class ClassicCatalogueStore:
    """SQLite store for Classical composers, work trees, performers, and resolution caches."""

    def __init__(self, db_path: Path):
        self.db_path = db_path
        self._lock = threading.RLock()
        self._conn: Optional[sqlite3.Connection] = None
        self._initialized = False

    def _connect(self) -> sqlite3.Connection:
        with self._lock:
            if self._conn is not None:
                return self._conn
            self.db_path.parent.mkdir(parents=True, exist_ok=True)
            conn = sqlite3.connect(
                self.db_path,
                timeout=10.0,
                check_same_thread=False,
            )
            conn.row_factory = sqlite3.Row
            conn.execute("PRAGMA busy_timeout=10000")
            try:
                conn.execute("PRAGMA journal_mode=WAL")
            except sqlite3.OperationalError:
                pass
            conn.execute("PRAGMA synchronous=NORMAL")
            self._conn = conn
            if not self._initialized:
                self._init_schema(conn)
                self._ensure_seeded(conn)
                self._initialized = True
            return conn

    def close(self) -> None:
        with self._lock:
            if self._conn is not None:
                try:
                    self._conn.close()
                except sqlite3.Error:
                    pass
                self._conn = None
            self._initialized = False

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

    def _ensure_seeded(self, conn: sqlite3.Connection) -> None:
        row = conn.execute(
            "SELECT value FROM catalogue_meta WHERE key = 'seed_version'"
        ).fetchone()
        if row and row["value"] == SEED_VERSION:
            return
        now = time.time()
        composer_names = {c["id"]: c["name"] for c in SEED_COMPOSERS}
        with conn:
            for c in SEED_COMPOSERS:
                conn.execute(
                    """
                    INSERT OR IGNORE INTO composers (
                        id, mbid, openopus_id, name, short_name, birth_year, death_year,
                        epoch, country, portrait_url, description, popular, recommended,
                        aliases_json, updated_at
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    (
                        c["id"],
                        c.get("mbid"),
                        c.get("openopus_id"),
                        c["name"],
                        c.get("short_name") or c["name"],
                        c.get("birth_year"),
                        c.get("death_year"),
                        c.get("epoch") or "Classical",
                        c.get("country"),
                        c.get("portrait_url"),
                        c.get("description"),
                        1 if c.get("popular") else 0,
                        1 if c.get("recommended") else 0,
                        json.dumps(c.get("aliases") or []),
                        now,
                    ),
                )
            for w in SEED_WORKS:
                search_text = _build_search_text(w, composer_names.get(w["composer_id"], ""))
                conn.execute(
                    """
                    INSERT OR IGNORE INTO works (
                        id, mbid, openopus_id, composer_id, title, title_original,
                        titles_json, catalogue_number, key_signature, genre, year,
                        nickname, instrumentation, popular, recommended, movements_json,
                        search_text, updated_at
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    (
                        w["id"],
                        w.get("mbid"),
                        w.get("openopus_id"),
                        w["composer_id"],
                        w["title"],
                        w.get("title_original") or w["title"],
                        json.dumps(w.get("titles") or {"en": w["title"]}, ensure_ascii=False),
                        w.get("catalogue_number"),
                        w.get("key"),
                        w.get("genre"),
                        w.get("year"),
                        w.get("nickname"),
                        w.get("instrumentation"),
                        1 if w.get("popular") else 0,
                        1 if w.get("recommended") else 0,
                        json.dumps(w.get("movements") or [], ensure_ascii=False),
                        search_text,
                        now,
                    ),
                )
            conn.execute(
                "INSERT OR REPLACE INTO catalogue_meta (key, value) VALUES ('seed_version', ?)",
                (SEED_VERSION,),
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
        }
        localized = select_work_title(work, lang=lang, prefer_original=prefer_original)
        work.update(localized)
        if composer is not None:
            work["composer"] = composer
        return work

    def list_epochs(self) -> list[str]:
        return list(EPOCHS)

    def list_composers(
        self,
        *,
        epoch: Optional[str] = None,
        query: Optional[str] = None,
        popular_only: bool = False,
        limit: int = 100,
    ) -> list[dict[str, Any]]:
        conn = self._connect()
        clauses: list[str] = []
        params: list[Any] = []
        if epoch:
            clauses.append("LOWER(epoch) = LOWER(?)")
            params.append(epoch.strip())
        if popular_only:
            clauses.append("popular = 1")
        where = f"WHERE {' AND '.join(clauses)}" if clauses else ""
        sql = f"SELECT * FROM composers {where} ORDER BY recommended DESC, popular DESC, name ASC LIMIT ?"
        params.append(max(1, min(limit, 500)))
        with self._lock:
            rows = conn.execute(sql, params).fetchall()
        items = [self._row_to_composer(r) for r in rows]
        if query:
            folded_q = fold_text(query)
            items = [
                c for c in items
                if folded_q in fold_text(f"{c['name']} {c['short_name']} {' '.join(c['aliases'])}")
            ]
        return items

    def list_works(
        self,
        *,
        composer_id: Optional[str] = None,
        genre: Optional[str] = None,
        epoch: Optional[str] = None,
        popular_only: bool = False,
        recommended_only: bool = False,
        lang: str = "en",
        prefer_original: bool = False,
        limit: int = 100,
    ) -> list[dict[str, Any]]:
        conn = self._connect()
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
        where = f"WHERE {' AND '.join(clauses)}" if clauses else ""
        sql = (
            f"SELECT w.*, c.id AS c_id, c.mbid AS c_mbid, c.openopus_id AS c_oo, c.name AS c_name, "
            f"c.short_name AS c_short, c.birth_year AS c_birth, c.death_year AS c_death, "
            f"c.epoch AS c_epoch, c.country AS c_country, c.portrait_url AS c_portrait, "
            f"c.description AS c_desc, c.popular AS c_pop, c.recommended AS c_rec, c.aliases_json AS c_aliases "
            f"FROM works w LEFT JOIN composers c ON w.composer_id = c.id "
            f"{where} ORDER BY w.recommended DESC, w.popular DESC, w.year ASC, w.title ASC LIMIT ?"
        )
        params.append(max(1, min(limit, 500)))
        with self._lock:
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
                }
                if r["c_id"]
                else None
            )
            out.append(self._row_to_work(r, lang=lang, prefer_original=prefer_original, composer=comp))
        return out

    def upsert_composer(self, composer: dict[str, Any]) -> dict[str, Any]:
        conn = self._connect()
        now = time.time()
        cid = str(composer["id"])
        with self._lock, conn:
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
        conn = self._connect()
        now = time.time()
        wid = str(work["id"])
        search_text = _build_search_text(work, composer_name)
        with self._lock, conn:
            conn.execute(
                """
                INSERT INTO works (
                    id, mbid, openopus_id, composer_id, title, title_original,
                    titles_json, catalogue_number, key_signature, genre, year,
                    nickname, instrumentation, popular, recommended, movements_json,
                    search_text, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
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
                    search_text = excluded.search_text,
                    updated_at = excluded.updated_at
                """,
                (
                    wid,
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
                    json.dumps(work.get("movements") or [], ensure_ascii=False),
                    search_text,
                    now,
                ),
            )
            row = conn.execute("SELECT * FROM works WHERE id = ?", (wid,)).fetchone()
        return self._row_to_work(row)

    def get_composer(
        self,
        composer_id: str,
        *,
        lang: str = "en",
        prefer_original: bool = False,
        live_fallback: bool = True,
        enrich_wikidata: bool = False,
    ) -> Optional[dict[str, Any]]:
        conn = self._connect()
        clean = str(composer_id or "").strip()
        with self._lock:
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
        works = self.list_works(
            composer_id=composer["id"],
            lang=lang,
            prefer_original=prefer_original,
            limit=300,
        )
        return {**composer, "works": works}

    def get_work(
        self,
        work_id: str,
        *,
        lang: str = "en",
        prefer_original: bool = False,
        live_fallback: bool = True,
    ) -> Optional[dict[str, Any]]:
        conn = self._connect()
        clean = str(work_id or "").strip()
        with self._lock:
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
                "movements": movements or [{"position": 1, "title": title, "titles": titles, "attacca_next": False}],
            },
            composer_name=composer_data["name"],
        )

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
        conn = self._connect()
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

        with self._lock:
            composer_rows = conn.execute("SELECT * FROM composers").fetchall()
            work_rows = conn.execute("SELECT * FROM works").fetchall()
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

    def hydrate_openopus(self) -> dict[str, int]:
        """Pull Open Opus CC0 dump as a curation layer without overwriting MusicBrainz IDs."""
        dump = openopus.fetch_dump()
        composers_raw = dump.get("composers") if isinstance(dump, dict) else None
        if not isinstance(composers_raw, list):
            return {"composers": 0, "works": 0}
        c_count = 0
        w_count = 0
        for comp in composers_raw:
            if not isinstance(comp, dict) or not comp.get("complete_name"):
                continue
            cid = f"oo:{comp.get('id') or fold_text(comp['complete_name']).replace(' ', '-')}"
            birth = str(comp.get("birth") or "")[:4]
            death = str(comp.get("death") or "")[:4]
            saved_c = self.upsert_composer({
                "id": cid,
                "openopus_id": str(comp.get("id") or ""),
                "name": collapse_text(comp["complete_name"]),
                "short_name": collapse_text(comp.get("name") or comp["complete_name"]),
                "birth_year": int(birth) if birth.isdigit() else None,
                "death_year": int(death) if death.isdigit() else None,
                "epoch": collapse_text(comp.get("epoch") or "Classical"),
                "portrait_url": comp.get("portrait") or None,
                "popular": str(comp.get("popular")) == "1",
                "recommended": str(comp.get("recommended")) == "1",
            })
            c_count += 1
            for work in comp.get("works") or []:
                if not isinstance(work, dict) or not work.get("title"):
                    continue
                wid = f"oo:work:{work.get('id') or fold_text(work['title']).replace(' ', '-')}"
                title = collapse_text(work["title"])
                cats = extract_catalogue_numbers(title)
                self.upsert_work(
                    {
                        "id": wid,
                        "openopus_id": str(work.get("id") or ""),
                        "composer_id": saved_c["id"],
                        "title": title,
                        "title_original": title,
                        "titles": {"en": title},
                        "catalogue_number": cats[0].raw if cats else None,
                        "key": extract_key_signature(title),
                        "genre": str(work.get("genre") or "classical").lower(),
                        "nickname": collapse_text(work.get("subtitle") or "") or None,
                        "popular": str(work.get("popular")) == "1",
                        "recommended": str(work.get("recommended")) == "1",
                        "movements": [{"position": 1, "title": title, "titles": {"en": title}, "attacca_next": False}],
                    },
                    composer_name=saved_c["name"],
                )
                w_count += 1
        return {"composers": c_count, "works": w_count}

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
        conn = self._connect()
        pid = str(performer["id"])
        meta = {
            k: v for k, v in performer.items()
            if k not in {"id", "name", "role", "instrument"}
        }
        with self._lock, conn:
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
        conn = self._connect()
        with self._lock:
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
        conn = self._connect()
        with self._lock:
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
        conn = self._connect()
        with self._lock, conn:
            conn.execute(
                """
                INSERT OR REPLACE INTO interpretations_cache (work_id, payload_json, fetched_at)
                VALUES (?, ?, ?)
                """,
                (work_id, json.dumps(payload, ensure_ascii=False), time.time()),
            )

    def find_cached_recording(self, recording_id: str) -> Optional[tuple[str, dict[str, Any]]]:
        conn = self._connect()
        with self._lock:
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
        conn = self._connect()
        key = f"{recording_id}:{release_id or 'primary'}"
        with self._lock:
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
            return json.loads(row["payload_json"])
        except ValueError:
            return None

    def get_recording_statuses(self, recording_ids: list[str]) -> dict[str, dict[str, Any]]:
        if not recording_ids:
            return {}
        conn = self._connect()
        placeholders = ",".join("?" for _ in recording_ids)
        with self._lock:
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
        conn = self._connect()
        key = f"{recording_id}:{release_id or 'primary'}"
        with self._lock, conn:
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
        conn = self._connect()
        with self._lock, conn:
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
        conn = self._connect()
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
        with self._lock:
            rows = conn.execute(sql, params).fetchall()
        out: list[dict[str, Any]] = []
        for r in rows:
            try:
                out.append(json.loads(r["payload_json"]))
            except ValueError:
                pass
        return out

    def get_trace(self, trace_id: str) -> Optional[dict[str, Any]]:
        conn = self._connect()
        with self._lock:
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
