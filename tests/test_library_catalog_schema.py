from dataclasses import replace
import sqlite3

import pytest

from shared import database
from shared.collection import library_catalog
from shared.database import DatabaseManager
from shared.collection.library_catalog import build_catalog_snapshot
from shared.collection.models import LibraryMetadata, Track


def _track(
    track_id: str,
    *,
    title: str = "Song",
    artist: str = "Artist",
    artists=None,
    album: str = "Album",
    album_artist: str | None = None,
    disc_number: int | None = None,
    disc_total: int | None = None,
    is_compilation: bool = False,
) -> Track:
    return Track(
        id=track_id,
        title=title,
        artist=artist,
        artists=artists,
        album=album,
        album_artist=album_artist,
        duration=180,
        file_hash=track_id,
        original_filename=f"{track_id}.flac",
        file_size=10,
        bitrate=900,
        format="flac",
        track_number=1,
        disc_number=disc_number,
        disc_total=disc_total,
        is_compilation=is_compilation,
    )


def _metadata(*tracks: Track) -> LibraryMetadata:
    return LibraryMetadata(version=1, tracks=list(tracks), playlists={}, settings={})


def test_sync_builds_first_class_albums_and_ordered_artists(tmp_path):
    collaboration = _track(
        "a1",
        artist="Björk & Rosalía",
        artists=["Björk", "Rosalía"],
        album="Same Name",
        album_artist="Björk",
        disc_number=2,
        disc_total=3,
    )
    homonym = _track("b1", artist="Another Artist", album="Same Name")
    compilation = _track(
        "c1",
        artist="Guest",
        album="Summer Collection",
        is_compilation=True,
    )
    db = DatabaseManager(str(tmp_path / "library.db"))
    db.sync_from_metadata(_metadata(collaboration, homonym, compilation))

    albums = db.get_albums()
    assert len(albums) == 3
    assert len({row["id"] for row in albums if row["album"] == "Same Name"}) == 2
    assert next(row for row in albums if row["album"] == "Summer Collection")["artist"] == "Various Artists"

    [stored] = db.get_tracks_by_album_id(next(row["id"] for row in albums if row["artist"] == "Björk"))
    assert stored.artists == ["Björk", "Rosalía"]
    assert stored.disc_number == 2
    assert stored.disc_total == 3

    artist_rows = {row["name"]: row for row in db.get_artists()}
    assert artist_rows["Björk"]["track_count"] == 1
    assert artist_rows["Rosalía"]["track_count"] == 1
    assert artist_rows["Various Artists"]["album_count"] == 1


def test_an_album_page_without_a_size_is_the_whole_list(tmp_path):
    """Subsonic always names a page; the player's grid renders the lot at once."""
    db = DatabaseManager(str(tmp_path / "library.db"))
    db.sync_from_metadata(
        _metadata(*[_track(f"t{i}", artist=f"Artist {i}", album=f"Album {i}") for i in range(12)])
    )

    assert len(db.get_albums_page("alphabeticalByName", size=5)) == 5
    assert len(db.get_albums_page("alphabeticalByName", size=None)) == 12


def test_release_years_are_counted_per_record_not_per_track(tmp_path):
    db = DatabaseManager(str(tmp_path / "library.db"))
    long_player = [_track(f"l{i}", album="Long Player") for i in range(4)]
    single = _track("s", artist="Other", album="Single")
    for track in [*long_player, single]:
        track.year = 1999 if track.album == "Long Player" else 2004

    db.sync_from_metadata(_metadata(*long_player, single))

    assert db.get_years() == [
        {"year": 2004, "album_count": 1, "track_count": 1},
        {"year": 1999, "album_count": 1, "track_count": 4},
    ]


def test_legacy_artist_display_is_never_split_heuristically(tmp_path):
    db = DatabaseManager(str(tmp_path / "library.db"))
    db.sync_from_metadata(_metadata(_track("funk", artist="Earth, Wind & Fire")))

    performers = [row for row in db.get_artists() if row["track_count"]]
    assert [row["name"] for row in performers] == ["Earth, Wind & Fire"]


def test_catalog_ids_are_stable_across_case_spacing_and_input_order():
    left = _track("one", artist="Björk", album="Debut", album_artist="Björk")
    right = _track("two", artist=" björk ", album="  debut ", album_artist="BJÖRK")

    first = build_catalog_snapshot([left, right])
    second = build_catalog_snapshot([right, left])

    assert {row.id for row in first.artists} == {row.id for row in second.artists}
    assert {row.id for row in first.albums} == {row.id for row in second.albums}
    assert len(first.artists) == 1
    assert len(first.albums) == 1


def test_personal_state_survives_resync_and_source_removal(tmp_path):
    db = DatabaseManager(str(tmp_path / "library.db"))
    db.sync_from_metadata(_metadata(_track("keep"), _track("remove")))
    assert db.set_track_rating("keep", 5) is True
    assert db.record_track_play("keep", 100) is True
    assert db.record_track_play("keep", 90) is True
    assert db.set_track_rating("remove", 3) is True
    assert db.record_track_play("remove", 110) is True

    db.sync_from_metadata(_metadata(_track("keep", title="Renamed")))
    assert db.get_track_user_state("keep") == {
        "play_count": 2,
        "rating": 5,
        "last_played_at": 100,
    }
    assert db.get_track_user_state("remove") == {"play_count": 1, "rating": 3, "last_played_at": 110}
    assert db.get_tracks_by_ids(["remove"]) == []


@pytest.mark.parametrize("rating", [0, 6, 2.5, True])
def test_rating_contract_rejects_values_outside_one_to_five(tmp_path, rating):
    db = DatabaseManager(str(tmp_path / "library.db"))
    db.sync_from_metadata(_metadata(_track("t")))
    with pytest.raises(ValueError):
        db.set_track_rating("t", rating)


def test_existing_flat_database_is_backfilled_on_upgrade(tmp_path):
    path = tmp_path / "legacy.db"
    db = DatabaseManager(str(path))
    with db._get_connection() as conn:
        # A column the old schema had and the current one retired.
        conn.execute("ALTER TABLE tracks ADD COLUMN compressed BOOLEAN")
        conn.execute(
            "INSERT INTO tracks (id, title, artist, album, duration, file_hash, original_filename, compressed, file_size, bitrate, format) "
            "VALUES ('legacy', 'Song', 'Legacy Artist', 'Legacy Album', 180, 'hash', 'song.mp3', 0, 10, 128, 'mp3')"
        )
        conn.execute("DROP TABLE track_user_state")
        conn.execute("DROP TABLE track_artists")
        conn.execute("DROP TABLE albums")
        conn.execute("DROP TABLE artists")
        conn.execute("ALTER TABLE tracks DROP COLUMN album_id")
        conn.execute("ALTER TABLE tracks DROP COLUMN is_compilation")
        conn.execute("ALTER TABLE tracks DROP COLUMN disc_total")
        conn.execute("ALTER TABLE tracks DROP COLUMN disc_number")

    upgraded = DatabaseManager(str(path))

    assert upgraded.get_albums()[0]["album"] == "Legacy Album"
    assert upgraded.get_artists()[0]["name"] == "Legacy Artist"
    with upgraded._get_connection() as conn:
        columns = {row[1] for row in conn.execute("PRAGMA table_info(tracks)")}
    assert "compressed" not in columns
    assert upgraded.get_track("legacy").title == "Song"


def test_new_track_fields_round_trip_through_json_and_sqlite(tmp_path):
    original = _track(
        "structured",
        artists=["One", "Two"],
        artist="One & Two",
        disc_number=1,
        disc_total=2,
        is_compilation=True,
    )
    serialized = _metadata(original).to_json()
    [parsed] = LibraryMetadata.from_json(serialized).tracks
    assert parsed.artists == ["One", "Two"]
    assert parsed.disc_number == 1
    assert parsed.disc_total == 2
    assert parsed.is_compilation is True

    db = DatabaseManager(str(tmp_path / "library.db"))
    db.sync_from_metadata(_metadata(parsed))
    [stored] = db.get_all_tracks()
    assert stored.artists == ["One", "Two"]
    assert stored.is_compilation is True


def _next_start(path):
    """What the next engine start sees: the schema is reconciled afresh."""
    database._SCHEMA_READY.pop(str(path), None)
    return DatabaseManager(str(path))


def _count_rebuilds(monkeypatch, path):
    calls = []
    original = DatabaseManager._replace_catalog_projection

    def counted(conn, tracks):
        # Background work may initialize another user or instance database.
        # Only the library under test belongs to this rebuild count.
        databases = conn.execute("PRAGMA database_list").fetchall()
        if any(name == "main" and filename == str(path.resolve()) for _, name, filename in databases):
            calls.append(1)
        return original(conn, tracks)

    monkeypatch.setattr(DatabaseManager, "_replace_catalog_projection", staticmethod(counted))
    return calls


def test_a_projection_version_bump_rebuilds_each_library_once(tmp_path, monkeypatch):
    path = tmp_path / "library.db"
    db = DatabaseManager(str(path))
    db.sync_from_metadata(_metadata(_track("a", artist="Old Name")))
    with db._get_connection() as conn:
        # The stored track now projects differently, as it would under new rules.
        conn.execute("UPDATE tracks SET artist = 'New Name' WHERE id = 'a'")
    rebuilds = _count_rebuilds(monkeypatch, path)

    # Same rules: a start costs a read, not a rebuild.
    assert [row["name"] for row in _next_start(path).get_artists()] == ["Old Name"]
    assert rebuilds == []

    monkeypatch.setattr(library_catalog, "PROJECTION_VERSION", library_catalog.PROJECTION_VERSION + 1)
    assert [row["name"] for row in _next_start(path).get_artists()] == ["New Name"]
    _next_start(path)
    assert rebuilds == [1]


def test_a_rebuild_projects_tracks_in_manifest_order(tmp_path, monkeypatch):
    # An album takes the first year it meets; rowid order would pick 1999.
    first = replace(_track("a"), year=1999)
    second = replace(_track("b"), year=2001)
    path = tmp_path / "library.db"
    db = DatabaseManager(str(path))
    db.sync_from_metadata(_metadata(first, second))
    db.sync_from_metadata(_metadata(second, first))
    assert [row["year"] for row in db.get_albums()] == [2001]

    monkeypatch.setattr(library_catalog, "PROJECTION_VERSION", library_catalog.PROJECTION_VERSION + 1)
    assert [row["year"] for row in _next_start(path).get_albums()] == [2001]


def test_a_podcast_only_library_is_not_rebuilt_on_every_start(tmp_path, monkeypatch):
    path = tmp_path / "library.db"
    episode = replace(_track("episode"), media_kind="podcast_episode")
    DatabaseManager(str(path)).sync_from_metadata(_metadata(episode))
    rebuilds = _count_rebuilds(monkeypatch, path)
    _next_start(path)
    assert rebuilds == []


def test_a_library_without_a_recorded_version_is_rebuilt(tmp_path, monkeypatch):
    # Every library written before the version existed.
    path = tmp_path / "library.db"
    db = DatabaseManager(str(path))
    db.sync_from_metadata(_metadata(_track("a")))
    with db._get_connection() as conn:
        conn.execute("DELETE FROM library_info WHERE key = 'catalog_projection_version'")
    rebuilds = _count_rebuilds(monkeypatch, path)
    _next_start(path)
    _next_start(path)
    assert rebuilds == [1]


def test_rebuild_counter_ignores_other_databases(tmp_path, monkeypatch):
    path = tmp_path / "library.db"
    rebuilds = _count_rebuilds(monkeypatch, path)
    DatabaseManager(str(tmp_path / "other.db"))
    assert rebuilds == []
    DatabaseManager(str(path))
    assert rebuilds == [1]
    _next_start(path)
    assert rebuilds == [1]
