"""Separate per-account Classic library store and Soundsible import (C10, Q7)."""

from __future__ import annotations

import hashlib
import json
import logging
import sqlite3
import threading
import time
import uuid
from pathlib import Path
from typing import Any, Optional

from shared.audio_files import AudioProcessor
from shared.classic import parser
from shared.database import USER_DB_FILENAME, SQLiteFile, user_db
from shared.user_context import require_user_id, user_config_dir

logger = logging.getLogger(__name__)

CLASSIC_LIBRARY_FILENAME = "classic_library.db"

_LIB_LOCK = threading.Lock()
_LIB_STORES: dict[str, "ClassicLibraryStore"] = {}

DEFAULT_PREFERENCES: dict[str, Any] = {
    "title_language_mode": "app",  # "app" | "original"
    "developer_traces": False,
}


def classic_library_path(user_id: Optional[str] = None, *, create: bool = True) -> Path:
    uid = user_id or require_user_id()
    return user_config_dir(uid, create=create) / CLASSIC_LIBRARY_FILENAME


def get_classic_library_store(user_id: Optional[str] = None) -> "ClassicLibraryStore":
    path = classic_library_path(user_id, create=True).resolve()
    key = str(path)
    with _LIB_LOCK:
        store = _LIB_STORES.get(key)
        if store is None:
            store = ClassicLibraryStore(path)
            _LIB_STORES[key] = store
        return store


def close_classic_library_stores() -> None:
    with _LIB_LOCK:
        stores = list(_LIB_STORES.values())
        _LIB_STORES.clear()
    for store in stores:
        store.close()


class ClassicLibraryStore(SQLiteFile):
    """Per-account SQLite store isolated from Soundsible's `library.db`."""

    row_factory = sqlite3.Row

    def _prepare(self, conn: sqlite3.Connection) -> None:
        self._init_schema(conn)

    def _init_schema(self, conn: sqlite3.Connection) -> None:
        conn.executescript(
            """
            CREATE TABLE IF NOT EXISTS saved_works (
                work_id TEXT PRIMARY KEY,
                payload_json TEXT NOT NULL,
                saved_at REAL NOT NULL
            );
            CREATE TABLE IF NOT EXISTS saved_recordings (
                recording_id TEXT PRIMARY KEY,
                work_id TEXT NOT NULL,
                favourite INTEGER NOT NULL DEFAULT 0,
                payload_json TEXT NOT NULL,
                saved_at REAL NOT NULL
            );
            CREATE TABLE IF NOT EXISTS saved_composers (
                composer_id TEXT PRIMARY KEY,
                payload_json TEXT NOT NULL,
                saved_at REAL NOT NULL
            );
            CREATE TABLE IF NOT EXISTS saved_performers (
                performer_id TEXT PRIMARY KEY,
                payload_json TEXT NOT NULL,
                saved_at REAL NOT NULL
            );
            CREATE TABLE IF NOT EXISTS classic_playlists (
                id TEXT PRIMARY KEY,
                name TEXT NOT NULL,
                description TEXT NOT NULL DEFAULT '',
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL
            );
            CREATE TABLE IF NOT EXISTS classic_playlist_items (
                id TEXT PRIMARY KEY,
                playlist_id TEXT NOT NULL,
                position INTEGER NOT NULL,
                work_id TEXT NOT NULL,
                recording_id TEXT,
                payload_json TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_cpi_playlist ON classic_playlist_items(playlist_id, position);

            CREATE TABLE IF NOT EXISTS listening_history (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                work_id TEXT NOT NULL,
                recording_id TEXT,
                title TEXT,
                composer_name TEXT,
                performers_summary TEXT,
                cover TEXT,
                played_at REAL NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_history_played ON listening_history(played_at DESC);

            CREATE TABLE IF NOT EXISTS classic_preferences (
                key TEXT PRIMARY KEY,
                value_json TEXT NOT NULL
            );
            """
        )
        conn.commit()

    def get_preferences(self) -> dict[str, Any]:
        prefs = dict(DEFAULT_PREFERENCES)
        with self._get_connection() as conn:
            rows = conn.execute("SELECT key, value_json FROM classic_preferences").fetchall()
        for row in rows:
            try:
                prefs[row["key"]] = json.loads(row["value_json"])
            except ValueError:
                pass
        return prefs

    def update_preferences(self, patch: dict[str, Any]) -> dict[str, Any]:
        current = self.get_preferences()
        if "title_language_mode" in patch:
            mode = str(patch["title_language_mode"] or "").strip().lower()
            if mode in ("app", "original"):
                current["title_language_mode"] = mode
        if "developer_traces" in patch:
            current["developer_traces"] = bool(patch["developer_traces"])
        with self._get_connection() as conn:
            for key, value in current.items():
                conn.execute(
                    "INSERT OR REPLACE INTO classic_preferences (key, value_json) VALUES (?, ?)",
                    (key, json.dumps(value)),
                )
        return current

    def save_item(self, kind: str, item: dict[str, Any]) -> None:
        now = time.time()
        payload = json.dumps(item, ensure_ascii=False)
        with self._get_connection() as conn:
            if kind == "work":
                conn.execute(
                    "INSERT OR REPLACE INTO saved_works (work_id, payload_json, saved_at) VALUES (?, ?, ?)",
                    (str(item["id"]), payload, now),
                )
            elif kind == "recording":
                fav = 1 if item.get("favourite") else 0
                conn.execute(
                    """
                    INSERT INTO saved_recordings (recording_id, work_id, favourite, payload_json, saved_at)
                    VALUES (?, ?, ?, ?, ?)
                    ON CONFLICT(recording_id) DO UPDATE SET
                        work_id = excluded.work_id,
                        favourite = MAX(saved_recordings.favourite, excluded.favourite),
                        payload_json = excluded.payload_json
                    """,
                    (str(item["id"]), str(item.get("work_id") or ""), fav, payload, now),
                )
            elif kind == "composer":
                conn.execute(
                    "INSERT OR REPLACE INTO saved_composers (composer_id, payload_json, saved_at) VALUES (?, ?, ?)",
                    (str(item["id"]), payload, now),
                )
            elif kind == "performer":
                conn.execute(
                    "INSERT OR REPLACE INTO saved_performers (performer_id, payload_json, saved_at) VALUES (?, ?, ?)",
                    (str(item["id"]), payload, now),
                )
            else:
                raise ValueError(f"Unsupported saved item kind: {kind}")

    def remove_item(self, kind: str, item_id: str) -> None:
        table_col = {
            "work": ("saved_works", "work_id"),
            "recording": ("saved_recordings", "recording_id"),
            "composer": ("saved_composers", "composer_id"),
            "performer": ("saved_performers", "performer_id"),
        }.get(kind)
        if not table_col:
            raise ValueError(f"Unsupported saved item kind: {kind}")
        table, col = table_col
        with self._get_connection() as conn:
            conn.execute(f"DELETE FROM {table} WHERE {col} = ?", (item_id,))

    def list_playlists(self) -> list[dict[str, Any]]:
        with self._get_connection() as conn:
            playlists = conn.execute(
                "SELECT * FROM classic_playlists ORDER BY updated_at DESC, name ASC"
            ).fetchall()
            items = conn.execute(
                "SELECT * FROM classic_playlist_items ORDER BY playlist_id, position ASC"
            ).fetchall()
        by_pid: dict[str, list[dict[str, Any]]] = {}
        for item in items:
            try:
                body = json.loads(item["payload_json"])
            except ValueError:
                body = {}
            body.update({
                "item_id": item["id"],
                "work_id": item["work_id"],
                "recording_id": item["recording_id"],
                "position": item["position"],
            })
            by_pid.setdefault(item["playlist_id"], []).append(body)
        return [
            {
                "id": row["id"],
                "name": row["name"],
                "description": row["description"],
                "created_at": row["created_at"],
                "updated_at": row["updated_at"],
                "items": by_pid.get(row["id"], []),
            }
            for row in playlists
        ]

    def create_playlist(self, name: str, description: str = "") -> dict[str, Any]:
        clean_name = str(name or "").strip()
        if not clean_name:
            raise ValueError("Playlist name is required")
        pid = f"cpl:{uuid.uuid4().hex[:12]}"
        now = time.time()
        with self._get_connection() as conn:
            conn.execute(
                "INSERT INTO classic_playlists (id, name, description, created_at, updated_at) VALUES (?, ?, ?, ?, ?)",
                (pid, clean_name, str(description or "").strip(), now, now),
            )
        return {
            "id": pid,
            "name": clean_name,
            "description": str(description or "").strip(),
            "created_at": now,
            "updated_at": now,
            "items": [],
        }

    def delete_playlist(self, playlist_id: str) -> None:
        with self._get_connection() as conn:
            conn.execute("DELETE FROM classic_playlist_items WHERE playlist_id = ?", (playlist_id,))
            conn.execute("DELETE FROM classic_playlists WHERE id = ?", (playlist_id,))

    def add_playlist_item(self, playlist_id: str, item: dict[str, Any]) -> dict[str, Any]:
        now = time.time()
        item_id = f"cpli:{uuid.uuid4().hex[:12]}"
        with self._get_connection() as conn:
            exists = conn.execute(
                "SELECT 1 FROM classic_playlists WHERE id = ?",
                (playlist_id,),
            ).fetchone()
            if not exists:
                raise ValueError("Playlist not found")
            row = conn.execute(
                "SELECT COALESCE(MAX(position), 0) AS max_pos FROM classic_playlist_items WHERE playlist_id = ?",
                (playlist_id,),
            ).fetchone()
            pos = int(row["max_pos"] or 0) + 1
            conn.execute(
                """
                INSERT INTO classic_playlist_items (id, playlist_id, position, work_id, recording_id, payload_json)
                VALUES (?, ?, ?, ?, ?, ?)
                """,
                (
                    item_id,
                    playlist_id,
                    pos,
                    str(item["work_id"]),
                    item.get("recording_id"),
                    json.dumps(item, ensure_ascii=False),
                ),
            )
            conn.execute("UPDATE classic_playlists SET updated_at = ? WHERE id = ?", (now, playlist_id))
        return {**item, "item_id": item_id, "position": pos}

    def remove_playlist_item(self, playlist_id: str, item_id: str) -> None:
        with self._get_connection() as conn:
            conn.execute(
                "DELETE FROM classic_playlist_items WHERE playlist_id = ? AND id = ?",
                (playlist_id, item_id),
            )
            conn.execute("UPDATE classic_playlists SET updated_at = ? WHERE id = ?", (time.time(), playlist_id))

    def record_history(self, entry: dict[str, Any]) -> None:
        with self._get_connection() as conn:
            conn.execute(
                """
                INSERT INTO listening_history (
                    work_id, recording_id, title, composer_name, performers_summary, cover, played_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    str(entry.get("work_id") or ""),
                    entry.get("recording_id"),
                    entry.get("title"),
                    entry.get("composer_name"),
                    entry.get("performers_summary"),
                    entry.get("cover"),
                    time.time(),
                ),
            )
            conn.execute(
                """
                DELETE FROM listening_history WHERE id NOT IN (
                    SELECT id FROM listening_history ORDER BY played_at DESC LIMIT 100
                )
                """
            )

    def list_history(self, limit: int = 20) -> list[dict[str, Any]]:
        with self._get_connection() as conn:
            rows = conn.execute(
                "SELECT * FROM listening_history ORDER BY played_at DESC LIMIT ?",
                (max(1, min(limit, 100)),),
            ).fetchall()
        return [
            {
                "id": r["id"],
                "work_id": r["work_id"],
                "recording_id": r["recording_id"],
                "title": r["title"],
                "composer_name": r["composer_name"],
                "performers_summary": r["performers_summary"],
                "cover": r["cover"],
                "played_at": r["played_at"],
            }
            for r in rows
        ]

    def get_library_snapshot(self) -> dict[str, Any]:

        def load_table(sql: str) -> list[dict[str, Any]]:
            with self._get_connection() as conn:
                rows = conn.execute(sql).fetchall()
            out: list[dict[str, Any]] = []
            for row in rows:
                try:
                    data = json.loads(row["payload_json"])
                except ValueError:
                    continue
                if "favourite" in row.keys():
                    data["favourite"] = bool(row["favourite"])
                data["saved_at"] = row["saved_at"]
                out.append(data)
            return out

        return {
            "works": load_table("SELECT payload_json, saved_at FROM saved_works ORDER BY saved_at DESC"),
            "recordings": load_table("SELECT payload_json, favourite, saved_at FROM saved_recordings ORDER BY saved_at DESC"),
            "composers": load_table("SELECT payload_json, saved_at FROM saved_composers ORDER BY saved_at DESC"),
            "performers": load_table("SELECT payload_json, saved_at FROM saved_performers ORDER BY saved_at DESC"),
            "playlists": self.list_playlists(),
            "history": self.list_history(limit=24),
            "preferences": self.get_preferences(),
        }


LOCAL_LIBRARY_LABEL = "Local Soundsible Library"


def release_year(value: Any) -> Optional[int]:
    """The year of a release date written as a year, ``YYYYMMDD`` or ``YYYY-MM-DD``."""
    digits = str(value or "").strip()[:4]
    if len(digits) == 4 and digits.isdigit() and 1000 <= int(digits) <= 2999:
        return int(digits)
    return None


def hydrate_library_snapshot(
    snapshot: dict[str, Any],
    catalogue: Any,
    *,
    lang: str = "en",
    prefer_original: bool = False,
) -> dict[str, Any]:
    """Show what the listener saved as the catalogue describes it now.

    A saved item keeps the copy taken when it was saved: an imported work has
    no year or movements, a title is in the language of that moment, and a
    recording saved without its work cannot say what it is a recording of.
    The catalogue entry, in the language asked for, replaces the stored copy
    wherever the catalogue still knows the work; the stored copy stays for the
    rest, so nothing saved disappears.
    """
    works: dict[str, Optional[dict[str, Any]]] = {}

    def current(work_id: Any) -> Optional[dict[str, Any]]:
        key = str(work_id or "")
        if not key:
            return None
        if key not in works:
            try:
                works[key] = catalogue.get_work(key, lang=lang, prefer_original=prefer_original, live_fallback=False)
            except Exception:
                logger.debug("Classic library: could not read work %s", key, exc_info=True)
                works[key] = None
        return works[key]

    hydrated_works = []
    for saved in snapshot.get("works") or []:
        work = current(saved.get("id"))
        hydrated_works.append({**saved, **work, "saved_at": saved.get("saved_at")} if work else saved)
    snapshot["works"] = hydrated_works

    for recording in snapshot.get("recordings") or []:
        work = current(recording.get("work_id"))
        if work:
            recording["work"] = work
        if recording.get("year") is not None:
            recording["year"] = release_year(recording["year"])
        if recording.get("label") == LOCAL_LIBRARY_LABEL:
            recording["label"] = None

    for playlist in snapshot.get("playlists") or []:
        for item in playlist.get("items") or []:
            work = current(item.get("work_id"))
            if work:
                item["work"] = work
                item["title"] = work.get("display_title") or work.get("title") or item.get("title")

    for entry in snapshot.get("history") or []:
        work = current(entry.get("work_id"))
        if work:
            entry["title"] = work.get("display_title") or work.get("title") or entry.get("title")
            composer = work.get("composer") or {}
            entry["composer_name"] = composer.get("name") or entry.get("composer_name")
    return snapshot


def _match_soundsible_track(track: Any, catalogue: Any) -> Optional[dict[str, Any]]:
    """Recognize whether a Soundsible library track corresponds to a Classic work."""
    tags: dict[str, Any] = {}
    if getattr(track, "local_path", None):
        local_file = Path(track.local_path)
        if local_file.is_file():
            tags = AudioProcessor.read_tags(str(local_file))

    work_mbid = tags.get("work_mbid")
    if work_mbid:
        work = catalogue.get_work(work_mbid, live_fallback=False)
        if work:
            return {
                "work": work,
                "movement_index": tags.get("movement_number") or 1,
                "score": 1.0,
                "tags": tags,
                "reason": "work_mbid_tag",
            }

    composer_hint = str(tags.get("composer") or "").strip()
    work_hint = str(tags.get("work") or "").strip()
    mvt_title = str(tags.get("movement_name") or track.title or "").strip()

    query = " ".join(part for part in (composer_hint, work_hint or track.title) if part).strip()
    if not query:
        return None
    search_hits = catalogue.search_catalogue(query, live_musicbrainz=False, limit=6)
    candidates = search_hits.get("works") or []
    if not candidates and track.album:
        candidates = catalogue.search_catalogue(f"{composer_hint} {track.album}".strip(), live_musicbrainz=False, limit=6).get("works") or []

    synthetic_title = f"{work_hint}: {mvt_title}" if work_hint and mvt_title and work_hint not in mvt_title else (work_hint or track.title)
    best_match: Optional[dict[str, Any]] = None
    best_score = 0.0
    for work in candidates:
        comp = work.get("composer") or {}
        score_res = parser.score_track_for_work(
            {
                "title": synthetic_title,
                "album_title": track.album,
                "artist_name": composer_hint or track.artist,
                "contributors": [{"name": composer_hint}] if composer_hint else [],
            },
            work,
            comp,
        )
        if score_res["matched"] and score_res["score"] > best_score:
            best_score = score_res["score"]
            best_match = {
                "work": work,
                "movement_index": tags.get("movement_number") or score_res["movement_index"] or 1,
                "score": score_res["score"],
                "tags": tags,
                "reason": "c4_tags" if (composer_hint or work_hint) else "title_parser",
            }
    return best_match


def preview_soundsible_import(catalogue: Any, *, user_id: Optional[str] = None) -> dict[str, Any]:
    """Read Soundsible's library read-only and identify classical works and playlists."""
    uid = user_id or require_user_id()
    soundsible_db_path = user_config_dir(uid, create=False) / USER_DB_FILENAME
    if not soundsible_db_path.is_file():
        return {
            "works": [],
            "playlists": [],
            "tracks_scanned": 0,
            "matched_tracks": 0,
        }

    metadata = user_db(uid).load_library_metadata()
    tracks_by_id = {t.id: t for t in metadata.tracks}

    grouped: dict[tuple[str, str], dict[str, Any]] = {}
    matched_by_track_id: dict[str, tuple[str, str]] = {}
    matched_tracks = 0

    for tr in metadata.tracks:
        if getattr(tr, "media_kind", None) == "podcast_episode":
            continue
        match = _match_soundsible_track(tr, catalogue)
        if not match:
            continue
        matched_tracks += 1
        work = match["work"]
        album_name = tr.album or work.get("display_title") or work.get("title") or "Local recording"
        group_key = (work["id"], album_name)
        matched_by_track_id[tr.id] = group_key
        if group_key not in grouped:
            rec_seed = f"local:{work['id']}:{album_name}"
            rec_id = f"rec:local:{hashlib.sha1(rec_seed.encode('utf-8'), usedforsecurity=False).hexdigest()[:12]}"
            conductor = match["tags"].get("conductor")
            performer = conductor or tr.album_artist or tr.artist or "Local library"
            grouped[group_key] = {
                "work": work,
                "recording": {
                    "id": rec_id,
                    "work_id": work["id"],
                    "source": "local",
                    "performers": [{"id": f"perf:local:{hashlib.sha1(performer.encode(), usedforsecurity=False).hexdigest()[:8]}", "name": performer, "role": "conductor" if conductor else "performer"}],
                    "performers_summary": performer,
                    "year": release_year(tr.year),
                    "label": None,
                    "completeness": "local",
                    "movements": [],
                    "audio_status": {"status": "playable", "source_kind": "local_library"},
                },
                "reasons": set(),
            }
        grouped[group_key]["reasons"].add(match["reason"])
        grouped[group_key]["recording"]["movements"].append({
            "position": int(match["movement_index"] or (len(grouped[group_key]["recording"]["movements"]) + 1)),
            "title": tr.title,
            "duration": int(tr.duration or 0),
            "track_id": tr.id,
            "source": "local",
            "verified": True,
            "source_kind": "local_library",
        })

    works_out: list[dict[str, Any]] = []
    for entry in grouped.values():
        mvts = sorted(entry["recording"]["movements"], key=lambda m: m["position"])
        entry["recording"]["movements"] = mvts
        works_out.append({
            "work_id": entry["work"]["id"],
            "title": entry["work"].get("display_title") or entry["work"].get("title"),
            "composer": entry["work"].get("composer"),
            "recording": entry["recording"],
            "match_reasons": sorted(entry["reasons"]),
            "work": entry["work"],
        })

    playlists_out: list[dict[str, Any]] = []
    for pname, track_ids in (metadata.playlists or {}).items():
        items: list[dict[str, Any]] = []
        seen_groups: set[tuple[str, str]] = set()
        for tid in track_ids:
            gk = matched_by_track_id.get(tid)
            if gk and gk not in seen_groups and tid in tracks_by_id:
                seen_groups.add(gk)
                entry = grouped[gk]
                items.append({
                    "work_id": entry["work"]["id"],
                    "recording_id": entry["recording"]["id"],
                    "title": entry["work"].get("display_title") or entry["work"].get("title"),
                    "recording": entry["recording"],
                })
        if items:
            playlists_out.append({"name": pname, "items": items})

    return {
        "works": works_out,
        "playlists": playlists_out,
        "tracks_scanned": len(metadata.tracks),
        "matched_tracks": matched_tracks,
    }


def apply_soundsible_import(
    catalogue: Any,
    *,
    user_id: Optional[str] = None,
    work_ids: Optional[list[str]] = None,
    playlist_names: Optional[list[str]] = None,
) -> dict[str, Any]:
    """Copy recognized works, local recordings, and playlists into `classic_library.db`."""
    preview = preview_soundsible_import(catalogue, user_id=user_id)
    store = get_classic_library_store(user_id)
    allowed_works = set(work_ids) if work_ids is not None else None
    allowed_playlists = set(playlist_names) if playlist_names is not None else None

    imported_works = 0
    imported_recordings = 0
    imported_playlists = 0

    for row in preview["works"]:
        if allowed_works is not None and row["work_id"] not in allowed_works:
            continue
        store.save_item("work", row["work"])
        imported_works += 1
        comp = row.get("composer")
        if isinstance(comp, dict) and comp.get("id"):
            store.save_item("composer", comp)
        store.save_item("recording", row["recording"])
        imported_recordings += 1

    for plist in preview["playlists"]:
        if allowed_playlists is not None and plist["name"] not in allowed_playlists:
            continue
        created = store.create_playlist(plist["name"], "Imported from Soundsible")
        for item in plist["items"]:
            store.add_playlist_item(created["id"], item)
        imported_playlists += 1

    return {
        "status": "imported",
        "imported_works": imported_works,
        "imported_recordings": imported_recordings,
        "imported_playlists": imported_playlists,
    }
