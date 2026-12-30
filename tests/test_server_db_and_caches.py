"""Tests for SQLite connection pool eviction, WAL shutdown cleanup, and cache quarantine."""

from __future__ import annotations

import sqlite3

import pytest

from shared.database import SQLiteFile, close_database_managers, quarantine_corrupt_sqlite
from shared.media.artwork_variants import VariantCache
from shared.media.loudness import store as loudness_store


def test_sqlite_pool_evicts_corrupt_connection_on_database_error(tmp_path):
    db_file = SQLiteFile(tmp_path / "test.db")
    with db_file._get_connection() as conn:
        conn.execute("CREATE TABLE t (id INTEGER PRIMARY KEY)")
    assert db_file.pool_stats()["created"] == 1
    assert db_file.pool_stats()["idle"] == 1

    with pytest.raises(sqlite3.DatabaseError):
        with db_file._get_connection():
            raise sqlite3.DatabaseError("database disk image is malformed")

    assert db_file.pool_stats()["created"] == 0
    assert db_file.pool_stats()["idle"] == 0


def test_corrupt_cache_databases_auto_quarantine_and_recover(isolated_runtime, tmp_path):
    corrupt_path = tmp_path / "broken.sqlite3"
    corrupt_path.write_bytes(b"not a valid sqlite database header at all")

    quarantined = quarantine_corrupt_sqlite(corrupt_path)
    assert quarantined is not None
    assert quarantined.exists()
    assert not corrupt_path.exists()

    loudness_store.reset_connections()
    lpath = loudness_store.loudness_db_path()
    lpath.parent.mkdir(parents=True, exist_ok=True)
    lpath.write_bytes(b"corrupt loudness db bytes")
    store = loudness_store.LoudnessStore()
    assert store.coverage()["measured"] == 0
    assert list(lpath.parent.glob(f"{lpath.name}.corrupt.*"))
    loudness_store.reset_connections()

    variants_root = tmp_path / "variants"
    originals_root = tmp_path / "originals"
    variants_root.mkdir()
    originals_root.mkdir()
    (variants_root / "variants.sqlite3").write_bytes(b"corrupt variants db bytes")
    vstore = VariantCache(variants_root, originals_root)
    conn = vstore._connect_index()
    try:
        assert conn.execute("SELECT bytes FROM state").fetchone()[0] == 0
    finally:
        conn.close()
    assert list(variants_root.glob("variants.sqlite3.corrupt.*"))


def test_close_database_managers_folds_and_closes(isolated_runtime):
    from shared.database import instance_db

    mgr = instance_db()
    assert mgr.db_path.exists()
    close_database_managers()
    assert mgr.pool_stats()["idle"] == 0
