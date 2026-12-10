"""Tests for C10 isolated Classic per-user library and read-only Import from Soundsible."""

from __future__ import annotations

from pathlib import Path

from shared.classic import catalogue, library
from shared.components import account_uses_classic
from shared.database import user_db
from shared.collection.models import LibraryMetadata, Track
from shared.identity.user_context import user_config_dir


def test_classic_library_isolation_and_crud(isolated_runtime):
    uid_main_only = "soundsible-only-user"
    uid_classic = "classic-listener"

    # Regular Soundsible user never creates classic_library.db and reports False.
    assert account_uses_classic(uid_main_only) is False
    assert not (user_config_dir(uid_main_only, create=False) / library.CLASSIC_LIBRARY_FILENAME).exists()

    # Empty import preview when Soundsible library.db does not exist yet creates nothing.
    cat = catalogue.get_catalogue_store()
    empty_prev = library.preview_soundsible_import(cat, user_id=uid_main_only)
    assert empty_prev["works"] == []
    assert not (user_config_dir(uid_main_only, create=False) / library.CLASSIC_LIBRARY_FILENAME).exists()

    store = library.get_classic_library_store(uid_classic)
    work = cat.get_work("work:beethoven-symphony-5", lang="en")
    assert work is not None

    store.save_item("work", work)
    store.save_item("composer", work["composer"])
    store.save_item("recording", {"id": "rec:1", "work_id": work["id"], "performers_summary": "Carlos Kleiber"})
    store.save_item("performer", {"id": "perf:kleiber", "name": "Carlos Kleiber", "role": "conductor"})

    pl = store.create_playlist("Symphony Night", "Late works")
    added = store.add_playlist_item(pl["id"], {"work_id": work["id"], "title": work["display_title"]})
    store.record_history({"work_id": work["id"], "title": work["display_title"], "composer_name": "Beethoven"})

    snap = store.get_library_snapshot()
    assert len(snap["works"]) == 1
    assert len(snap["recordings"]) == 1
    assert len(snap["composers"]) == 1
    assert len(snap["performers"]) == 1
    assert len(snap["playlists"]) == 1
    assert len(snap["history"]) == 1
    assert account_uses_classic(uid_classic) is True

    # Preferences persistence
    assert store.get_preferences()["title_language_mode"] == "app"
    updated = store.update_preferences({"title_language_mode": "original", "developer_traces": True})
    assert updated == {"title_language_mode": "original", "developer_traces": True}

    store.remove_playlist_item(pl["id"], added["item_id"])
    assert store.list_playlists()[0]["items"] == []
    store.delete_playlist(pl["id"])
    store.remove_item("work", work["id"])
    assert store.get_library_snapshot()["works"] == []

    # Main user still has no Classic files.
    assert account_uses_classic(uid_main_only) is False
    library.close_classic_library_stores()
    cat.close()


def test_import_from_soundsible_reads_only_and_recognizes_classical_tracks(isolated_runtime, tmp_path: Path):
    uid = "shared-listener"
    sdb = user_db(uid)
    beethoven_file = tmp_path / "b5_m1.mp3"
    beethoven_file.write_bytes(b"ID3dummy")

    sdb.replace_library(
        LibraryMetadata(
            version=1,
            tracks=[
                Track(
                    id="trk-b5-1",
                    title="Symphony No. 5 in C Minor, Op. 67: I. Allegro con brio",
                    artist="Wiener Philharmoniker",
                    album="Beethoven 5 - Kleiber",
                    album_artist="Carlos Kleiber",
                    duration=439,
                    file_hash="hash-b5-1",
                    original_filename="b5_m1.mp3",
                    file_size=1024,
                    bitrate=320,
                    format="mp3",
                    local_path=str(beethoven_file),
                    track_number=1,
                ),
                Track(
                    id="trk-pop-1",
                    title="Digital Love",
                    artist="Daft Punk",
                    album="Discovery",
                    duration=298,
                    file_hash="hash-pop-1",
                    original_filename="digital_love.mp3",
                    file_size=1024,
                    bitrate=320,
                    format="mp3",
                ),
            ],
            playlists={"Concert Evenings": ["trk-b5-1", "trk-pop-1"]},
            settings={},
        )
    )
    db_path = user_config_dir(uid, create=False) / "library.db"
    before_mtime = db_path.stat().st_mtime_ns

    cat = catalogue.get_catalogue_store()
    preview = library.preview_soundsible_import(cat, user_id=uid)
    assert preview["tracks_scanned"] == 2
    assert preview["matched_tracks"] == 1
    assert len(preview["works"]) == 1
    assert preview["works"][0]["work_id"] == "work:beethoven-symphony-5"
    assert preview["playlists"][0]["name"] == "Concert Evenings"

    applied = library.apply_soundsible_import(cat, user_id=uid)
    assert applied == {
        "status": "imported",
        "imported_works": 1,
        "imported_recordings": 1,
        "imported_playlists": 1,
    }

    # Verify Soundsible's own library.db was not mutated by Classic import.
    assert db_path.stat().st_mtime_ns == before_mtime
    meta_after = sdb.load_library_metadata()
    assert len(meta_after.tracks) == 2
    assert meta_after.playlists.get("Concert Evenings") == ["trk-b5-1", "trk-pop-1"]

    snap = library.get_classic_library_store(uid).get_library_snapshot()
    assert snap["works"][0]["id"] == "work:beethoven-symphony-5"
    assert snap["recordings"][0]["source"] == "local"
    library.close_classic_library_stores()
    cat.close()


def test_release_year_keeps_only_a_plausible_four_digit_year():
    assert library.release_year("1963-05-01") == 1963
    assert library.release_year(2004) == 2004
    assert library.release_year("0000") is None
    assert library.release_year("unknown") is None
    assert library.release_year(None) is None


class _Catalogue:
    def __init__(self, works):
        self.works = works
        self.calls = []

    def get_work(self, work_id, *, lang, prefer_original, live_fallback):
        self.calls.append((work_id, lang, prefer_original, live_fallback))
        return self.works.get(work_id)


def test_hydrate_library_snapshot_describes_saved_items_as_the_catalogue_does_now():
    current = {
        "id": "work:x",
        "title": "Symphony No. 5",
        "display_title": "Sinfonía n.º 5",
        "year": 1808,
        "composer": {"name": "Ludwig van Beethoven"},
    }
    cat = _Catalogue({"work:x": current})
    snapshot = {
        "works": [
            {"id": "work:x", "title": "symphony 5 (import)", "saved_at": "2026-12-01"},
            {"id": "work:gone", "title": "Kept as saved", "saved_at": "2026-12-02"},
        ],
        "recordings": [
            {"id": "rec:1", "work_id": "work:x", "year": "2001-03-04", "label": library.LOCAL_LIBRARY_LABEL},
            {"id": "rec:2", "work_id": "work:gone", "year": None, "label": "DG"},
        ],
        "playlists": [{"items": [{"work_id": "work:x", "title": "old"}]}],
        "history": [{"work_id": "work:x", "title": "old", "composer_name": "old"}],
    }

    hydrated = library.hydrate_library_snapshot(snapshot, cat, lang="es", prefer_original=True)

    work, kept = hydrated["works"]
    assert work["display_title"] == "Sinfonía n.º 5" and work["year"] == 1808
    assert work["saved_at"] == "2026-12-01"
    assert kept == {"id": "work:gone", "title": "Kept as saved", "saved_at": "2026-12-02"}

    local, other = hydrated["recordings"]
    assert local["work"] is current and local["year"] == 2001 and local["label"] is None
    assert "work" not in other and other["label"] == "DG"

    assert hydrated["playlists"][0]["items"][0]["title"] == "Sinfonía n.º 5"
    assert hydrated["history"][0] == {
        "work_id": "work:x", "title": "Sinfonía n.º 5", "composer_name": "Ludwig van Beethoven",
    }
    # Each work is read once, in the language asked for, never from the network.
    assert sorted(cat.calls) == [("work:gone", "es", True, False), ("work:x", "es", True, False)]
