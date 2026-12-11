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

from shared.media.audio_files import AudioProcessor
from shared.classic.identification import IDENTIFICATION_VERSION, WorkIdentification, WorkIdentifier
from shared.database import USER_DB_FILENAME, SQLiteFile, user_db
from shared.identification import observation_from_track
from shared.identity.user_context import require_user_id, user_config_dir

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

    def imported_recordings(self, *, older_than: int) -> list[tuple[dict[str, Any], float]]:
        """Recordings an import saved with an identification older than ``older_than``."""
        with self._get_connection() as conn:
            rows = conn.execute(
                """
                SELECT payload_json, saved_at FROM saved_recordings
                WHERE json_extract(payload_json, '$.source') = 'local'
                  AND COALESCE(json_extract(payload_json, '$.identification_version'), 0) < ?
                """,
                (older_than,),
            ).fetchall()
        out: list[tuple[dict[str, Any], float]] = []
        for row in rows:
            try:
                out.append((json.loads(row["payload_json"]), float(row["saved_at"])))
            except ValueError:
                continue
        return out

    def saved_row(self, kind: str, item_id: str) -> Optional[tuple[dict[str, Any], float]]:
        table, col = {
            "work": ("saved_works", "work_id"),
            "composer": ("saved_composers", "composer_id"),
        }[kind]
        with self._get_connection() as conn:
            row = conn.execute(f"SELECT payload_json, saved_at FROM {table} WHERE {col} = ?", (item_id,)).fetchone()
        if row is None:
            return None
        try:
            return json.loads(row["payload_json"]), float(row["saved_at"])
        except ValueError:
            return None

    def work_has_recordings(self, work_id: str) -> bool:
        with self._get_connection() as conn:
            return conn.execute("SELECT 1 FROM saved_recordings WHERE work_id = ? LIMIT 1", (work_id,)).fetchone() is not None

    def composer_has_works(self, composer_id: str) -> bool:
        with self._get_connection() as conn:
            row = conn.execute(
                """
                SELECT 1 FROM saved_works
                WHERE json_extract(payload_json, '$.composer_id') = ?
                   OR json_extract(payload_json, '$.composer.id') = ?
                LIMIT 1
                """,
                (composer_id, composer_id),
            ).fetchone()
        return row is not None

    def playlist_items_for_recordings(self, recording_ids: set[str]) -> list[dict[str, Any]]:
        if not recording_ids:
            return []
        ids = sorted(recording_ids)
        with self._get_connection() as conn:
            rows = conn.execute(
                f"SELECT id, playlist_id, recording_id FROM classic_playlist_items "
                f"WHERE recording_id IN ({','.join('?' for _ in ids)})",
                ids,
            ).fetchall()
        return [{"id": r["id"], "playlist_id": r["playlist_id"], "recording_id": r["recording_id"]} for r in rows]

    def replace_playlist_item(self, item_id: str, item: dict[str, Any]) -> None:
        """Point a playlist item at another work and recording, keeping its place."""
        with self._get_connection() as conn:
            conn.execute(
                "UPDATE classic_playlist_items SET work_id = ?, recording_id = ?, payload_json = ? WHERE id = ?",
                (str(item["work_id"]), item.get("recording_id"), json.dumps(item, ensure_ascii=False), item_id),
            )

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


IMPORT_SOURCE = "soundsible_import"


def _identify_soundsible_track(
    track: Any, identifier: WorkIdentifier,
) -> tuple[Optional[WorkIdentification], dict[str, Any]]:
    """The catalogue work a Soundsible library track is (``None`` when it cannot be named), and its tags."""
    tags: dict[str, Any] = {}
    if getattr(track, "local_path", None):
        local_file = Path(track.local_path)
        if local_file.is_file():
            tags = AudioProcessor.read_tags(str(local_file))
    found = identifier.identify(observation_from_track(track, tags))
    return (found if found.verdict.resolved else None), tags


def _group_soundsible_tracks(
    tracks: list[Any],
    catalogue: Any,
    identifier: WorkIdentifier,
) -> tuple[dict[tuple[str, str], dict[str, Any]], dict[str, tuple[str, str]]]:
    """Identified tracks as local recordings: one per work and release."""
    grouped: dict[tuple[str, str], dict[str, Any]] = {}
    by_track: dict[str, tuple[str, str]] = {}
    works: dict[str, Optional[dict[str, Any]]] = {}
    for tr in tracks:
        if getattr(tr, "media_kind", None) == "podcast_episode":
            continue
        found, tags = _identify_soundsible_track(tr, identifier)
        if found is None or found.work_id is None:
            continue
        if found.work_id not in works:
            works[found.work_id] = catalogue.get_work(found.work_id, live_fallback=False)
        work = works[found.work_id]
        if not work:
            continue
        # Tracks of one release are one recording; without a release, those of one artist.
        album_name = tr.album or (f"artist:{tr.artist}" if tr.artist else work.get("title") or "Local recording")
        group_key = (work["id"], album_name)
        by_track[tr.id] = group_key
        if group_key not in grouped:
            rec_seed = f"local:{work['id']}:{album_name}"
            rec_id = f"rec:local:{hashlib.sha1(rec_seed.encode('utf-8'), usedforsecurity=False).hexdigest()[:12]}"
            conductor = tags.get("conductor")
            performer = conductor or tr.album_artist or tr.artist or "Local library"
            grouped[group_key] = {
                "work": {**work, "saved_by": IMPORT_SOURCE},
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
                    "saved_by": IMPORT_SOURCE,
                    "identification_version": IDENTIFICATION_VERSION,
                },
                "reasons": set(),
            }
        entry = grouped[group_key]
        entry["reasons"].add(found.basis)
        taken = {m["position"] for m in entry["recording"]["movements"]}
        position = found.movement
        if position is None or position in taken:
            # A track whose movement is not stated goes after the ones that are.
            position = max(taken, default=0) + 1
        entry["recording"]["movements"].append({
            "position": int(position),
            "title": tr.title,
            "duration": int(tr.duration or 0),
            "track_id": tr.id,
            "source": "local",
            "verified": True,
            "source_kind": "local_library",
        })
    for entry in grouped.values():
        entry["recording"]["movements"].sort(key=lambda m: m["position"])
    return grouped, by_track


def _soundsible_metadata(uid: str) -> Any:
    if not (user_config_dir(uid, create=False) / USER_DB_FILENAME).is_file():
        return None
    return user_db(uid).load_library_metadata()


def _playlist_item(entry: dict[str, Any]) -> dict[str, Any]:
    return {
        "work_id": entry["work"]["id"],
        "recording_id": entry["recording"]["id"],
        "title": entry["work"].get("display_title") or entry["work"].get("title"),
        "recording": entry["recording"],
    }


def preview_soundsible_import(catalogue: Any, *, user_id: Optional[str] = None) -> dict[str, Any]:
    """Read Soundsible's library read-only and identify classical works and playlists."""
    uid = user_id or require_user_id()
    metadata = _soundsible_metadata(uid)
    if metadata is None:
        return {
            "works": [],
            "playlists": [],
            "tracks_scanned": 0,
            "matched_tracks": 0,
        }

    tracks_by_id = {t.id: t for t in metadata.tracks}
    grouped, matched_by_track_id = _group_soundsible_tracks(metadata.tracks, catalogue, WorkIdentifier(catalogue))

    works_out = [
        {
            "work_id": entry["work"]["id"],
            "title": entry["work"].get("display_title") or entry["work"].get("title"),
            "composer": entry["work"].get("composer"),
            "recording": entry["recording"],
            "match_reasons": sorted(entry["reasons"]),
            "work": entry["work"],
        }
        for entry in grouped.values()
    ]

    playlists_out: list[dict[str, Any]] = []
    for pname, track_ids in (metadata.playlists or {}).items():
        items: list[dict[str, Any]] = []
        seen_groups: set[tuple[str, str]] = set()
        for tid in track_ids:
            gk = matched_by_track_id.get(tid)
            if gk and gk not in seen_groups and tid in tracks_by_id:
                seen_groups.add(gk)
                items.append(_playlist_item(grouped[gk]))
        if items:
            playlists_out.append({"name": pname, "items": items})

    return {
        "works": works_out,
        "playlists": playlists_out,
        "tracks_scanned": len(metadata.tracks),
        "matched_tracks": len(matched_by_track_id),
    }


def _save_imported(store: ClassicLibraryStore, work: dict[str, Any], recording: dict[str, Any]) -> None:
    store.save_item("work", work)
    comp = work.get("composer")
    if isinstance(comp, dict) and comp.get("id"):
        store.save_item("composer", {**comp, "saved_by": IMPORT_SOURCE})
    store.save_item("recording", recording)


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
        _save_imported(store, row["work"], row["recording"])
        imported_works += 1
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


_RECONCILE_LOCK = threading.Lock()
# A work or composer saved within this many seconds of an imported recording
# was saved by the import that saved the recording (imports before
# IDENTIFICATION_VERSION 1 did not mark what they saved).
_SAME_IMPORT_SEC = 5.0


def _saved_by_import(row: Optional[tuple[dict[str, Any], float]], imported_at: float) -> bool:
    if row is None:
        return False
    payload, saved_at = row
    return payload.get("saved_by") == IMPORT_SOURCE or abs(saved_at - imported_at) <= _SAME_IMPORT_SEC


def reconcile_soundsible_import(
    catalogue: Any,
    *,
    user_id: Optional[str] = None,
    store: Optional[ClassicLibraryStore] = None,
) -> dict[str, Any]:
    """Decide again the imports an older identification decided.

    Each imported recording carries the identification version that named its
    work. When that version is older, its tracks are identified again and the
    recording is replaced by what the current rules make of the same tracks.
    Only the import's own decisions change: a new work is saved where the old
    one is still in the library, the old one leaves only if the import saved
    it, playlist items that held the recording follow its tracks, and what the
    listener saved or removed themselves stays as they left it.
    """
    uid = user_id or require_user_id()
    store = store or get_classic_library_store(uid)
    with _RECONCILE_LOCK:
        stale = store.imported_recordings(older_than=IDENTIFICATION_VERSION)
        if not stale:
            return {"status": "current", "reidentified": 0}
        metadata = _soundsible_metadata(uid)
        if metadata is None:
            return {"status": "soundsible_library_missing", "reidentified": 0}
        tracks_by_id = {t.id: t for t in metadata.tracks}
        old_work_of_track: dict[str, str] = {}
        for recording, _ in stale:
            for movement in recording.get("movements") or []:
                tid = str(movement.get("track_id") or "")
                if tid in tracks_by_id and tid not in old_work_of_track:
                    old_work_of_track[tid] = str(recording.get("work_id") or "")
        grouped, by_track = _group_soundsible_tracks(
            [tracks_by_id[t] for t in old_work_of_track], catalogue, WorkIdentifier(catalogue),
        )
        saved_before = {wid for wid in set(old_work_of_track.values()) if store.saved_row("work", wid)}

        stale_ids = {recording["id"] for recording, _ in stale}
        for recording_id in stale_ids:
            store.remove_item("recording", recording_id)
        for group_key, entry in grouped.items():
            store.save_item("recording", entry["recording"])
            tracks = [tid for tid, key in by_track.items() if key == group_key]
            if any(old_work_of_track.get(tid) in saved_before for tid in tracks):
                _save_imported(store, entry["work"], entry["recording"])

        kept_works = {entry["work"]["id"] for entry in grouped.values()}
        for recording, imported_at in stale:
            work_id = str(recording.get("work_id") or "")
            if not work_id or work_id in kept_works or store.work_has_recordings(work_id):
                continue
            work_row = store.saved_row("work", work_id)
            if not _saved_by_import(work_row, imported_at):
                continue
            store.remove_item("work", work_id)
            composer_id = str((work_row[0].get("composer") or {}).get("id") or work_row[0].get("composer_id") or "")
            if composer_id and not store.composer_has_works(composer_id):
                if _saved_by_import(store.saved_row("composer", composer_id), work_row[1]):
                    store.remove_item("composer", composer_id)

        first_track = {
            recording["id"]: str((recording.get("movements") or [{}])[0].get("track_id") or "")
            for recording, _ in stale
        }
        for item in store.playlist_items_for_recordings(stale_ids):
            group_key = by_track.get(first_track.get(item["recording_id"], ""))
            if group_key:
                store.replace_playlist_item(item["id"], _playlist_item(grouped[group_key]))
            else:
                store.remove_playlist_item(item["playlist_id"], item["id"])

        return {"status": "reidentified", "reidentified": len(stale), "recordings": len(grouped)}
