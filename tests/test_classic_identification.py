"""Tests for Classic track -> work identification (C45) and the decisions derived from it."""

from __future__ import annotations

import json
import time

from shared.classic import catalogue, identification, interpretations, library
from shared.classic.identification import WorkIdentifier, compare, features_for
from shared.database import user_db
from shared.identification import Agreement, Observation
from shared.collection.models import LibraryMetadata, Track

GUARNIERI_2 = "work:oo-17879"
SHOSTAKOVICH_2 = "work:oo-4034"
RACHMANINOFF_2 = "work:rachmaninoff-piano-concerto-2"


def test_a_composer_named_in_the_title_decides_between_works_of_one_name(isolated_runtime):
    store = catalogue.get_catalogue_store()
    identifier = WorkIdentifier(store)

    upload = identifier.identify(Observation(
        title="Shostakovich - Piano Concerto No. 2: II. Andante", artists=("imusiciki",),
    ))
    assert upload.work_id == SHOSTAKOVICH_2
    assert upload.movement == 2

    # Without a composer, the title fits thirty works equally and names none.
    anonymous = identifier.identify(Observation(title="Piano Concerto No. 2: II. Andante", artists=("imusiciki",)))
    assert anonymous.work_id is None
    assert anonymous.verdict.status == "ambiguous"
    assert GUARNIERI_2 in anonymous.verdict.front

    # A catalogue number and key name the work without a composer.
    numbered = identifier.identify(Observation(title="Piano Concerto No. 2 in C minor, Op. 18: II. Adagio sostenuto"))
    assert numbered.work_id == RACHMANINOFF_2 and numbered.movement == 2
    store.close()


def test_a_composer_the_work_itself_names_is_not_another_composer(isolated_runtime):
    store = catalogue.get_catalogue_store()
    identifier = WorkIdentifier(store)
    brahms = store.get_work("work:oo-7826", live_fallback=False)
    assert brahms is not None and "Haydn" in brahms["title"]
    haydn = {pid for pid in identifier.names.credited("Joseph Haydn")}
    assert haydn
    claims = identifier.claims(Observation(title="Variations on a Theme by Joseph Haydn, Op. 56b"))
    assert claims.composers == frozenset(haydn)
    dims = compare(claims, features_for(brahms, "Johannes Brahms"), identifier.names, identifier.owners)
    assert dims["composer"] is Agreement.UNKNOWN
    assert dims["catalogue"] is Agreement.AGREE
    store.close()


def _deezer_fixture(monkeypatch):
    """A search for Guarnieri's concerto that returns other composers' second concertos too."""
    rachmaninoff = "Piano Concerto No. 2 in C Minor, Op. 18 : Rachmaninoff: Piano Concerto No. 2 in C Minor, Op. 18: "
    brahms = "Piano Concerto No. 2 in B-Flat Major, Op. 83 : Brahms: Piano Concerto No. 2 in B-Flat Major, Op. 83: "
    albums = {
        "1": {"id": 1, "title": "Guarnieri: Piano Concertos Nos. 1-4", "release_date": "2004-01-01",
              "contributors": [{"name": "Camargo Guarnieri"}, {"name": "Max Barros"}]},
        "2": {"id": 2, "title": "Rachmaninoff: Piano Concerto No. 2", "release_date": "2011-01-01",
              "contributors": [{"name": "Sergei Rachmaninov"}, {"name": "Yuja Wang"}]},
        "3": {"id": 3, "title": "Brahms: Piano Concerto No. 2", "release_date": "1985-01-01",
              "contributors": [{"name": "Johannes Brahms"}, {"name": "Krystian Zimerman"}]},
        "4": {"id": 4, "title": "Piano Concertos", "release_date": "2015-01-01",
              "contributors": [{"name": "Sergei Rachmaninov"}, {"name": "Lang Lang"}]},
    }
    tracks = {
        "1": [("Piano Concerto No. 2: I. Decidido", 480), ("Piano Concerto No. 2: II. Afetuoso: Scherzando", 420),
              ("Piano Concerto No. 2: III. Vivo", 300)],
        "2": [(rachmaninoff + "I. Moderato", 661), (rachmaninoff + "II. Adagio sostenuto", 655),
              (rachmaninoff + "III. Allegro scherzando", 635)],
        "3": [(brahms + "I. Allegro non troppo", 1094), (brahms + "II. Allegro appassionato", 555),
              (brahms + "III. Andante", 871)],
        # No composer in the titles: the release credits decide.
        "4": [("Piano Concerto No. 2: I. Moderato", 650), ("Piano Concerto No. 2: II. Adagio sostenuto", 640),
              ("Piano Concerto No. 2: III. Allegro scherzando", 630)],
    }
    rows = {
        aid: [
            {"id": int(aid) * 100 + i, "title": title, "duration": duration, "track_position": i, "disk_number": 1}
            for i, (title, duration) in enumerate(items, start=1)
        ]
        for aid, items in tracks.items()
    }
    search = [
        {**row, "album": {"id": int(aid), "title": albums[aid]["title"]}}
        for aid, items in rows.items() for row in items
    ]
    monkeypatch.setattr(
        "shared.providers.deezer.search_tracks_page",
        lambda q, limit=100, index=0: {"data": search if index == 0 else []},
    )
    monkeypatch.setattr("shared.providers.deezer.album", lambda aid: albums[str(aid)])
    monkeypatch.setattr("shared.providers.deezer.album_tracks", lambda aid: {"data": rows[str(aid)]})
    monkeypatch.setattr("shared.classic.openopus.lookup_performer_roles", lambda names: {})


def test_interpretations_hold_only_releases_of_the_work(isolated_runtime, monkeypatch):
    _deezer_fixture(monkeypatch)
    store = catalogue.get_catalogue_store()
    work = store.get_work(GUARNIERI_2, live_fallback=False)
    assert work is not None and not work["movements"]

    payload = interpretations.fetch_work_interpretations(work, work["composer"], catalogue=store, force_refresh=True)

    assert [r["primary_release"]["id"] for r in payload["recordings"]] == ["1"]
    titles = [m["title"] for m in payload["movements"]]
    assert titles == ["I. Decidido", "II. Afetuoso: Scherzando", "III. Vivo"]
    stored = store.get_work(GUARNIERI_2, live_fallback=False)
    assert stored["movements_source"] == "recordings" and len(stored["movements"]) == 3
    assert payload["identification_version"] == identification.IDENTIFICATION_VERSION
    store.close()


def test_a_new_identification_forgets_what_the_old_one_derived(isolated_runtime):
    store = catalogue.get_catalogue_store()
    store.set_work_movements(GUARNIERI_2, [{"position": 1, "title": "Rachmaninoff: I. Moderato"}], "recordings")
    store.set_cached_interpretations(GUARNIERI_2, {"work_id": GUARNIERI_2, "recordings": []})
    path = store.db_path
    with store._get_connection() as conn:
        conn.execute("UPDATE catalogue_meta SET value = '0' WHERE key = 'identification_version'")
    catalogue.close_catalogue_store()

    reopened = catalogue.get_catalogue_store(path)
    work = reopened.get_work(GUARNIERI_2, live_fallback=False)
    assert work["movements"] == [] and work["movements_source"] is None
    assert reopened.get_cached_interpretations(GUARNIERI_2) is None
    # Curated movements are never touched.
    assert reopened.get_work(RACHMANINOFF_2, live_fallback=False)["movements_source"] == "curated"
    reopened.close()


def _track(track_id: str, title: str, **extra) -> Track:
    return Track(
        id=track_id, title=title, artist=extra.pop("artist", "imusiciki"), album=extra.pop("album", ""),
        duration=365, file_hash=f"hash-{track_id}", original_filename=f"{track_id}.flac",
        file_size=1024, bitrate=837, format="flac", **extra,
    )


def test_imports_decided_by_an_older_identification_are_decided_again(isolated_runtime):
    uid = "classic-reimport"
    user_db(uid).replace_library(LibraryMetadata(
        version=1,
        tracks=[_track("t-shos", "Shostakovich - Piano Concerto No. 2: II. Andante")],
        playlists={},
        settings={},
    ))
    cat = catalogue.get_catalogue_store()
    store = library.get_classic_library_store(uid)

    # What the import before C45 saved: the Shostakovich upload as Guarnieri's concerto.
    guarnieri = cat.get_work(GUARNIERI_2, live_fallback=False)
    old_recording = {
        "id": "rec:local:old", "work_id": GUARNIERI_2, "source": "local", "completeness": "local",
        "movements": [{"position": 2, "title": "Shostakovich - Piano Concerto No. 2: II. Andante",
                       "track_id": "t-shos", "source": "local"}],
    }
    store.save_item("work", guarnieri)
    store.save_item("composer", guarnieri["composer"])
    store.save_item("recording", old_recording)
    playlist = store.create_playlist("Concertos", "Imported from Soundsible")
    store.add_playlist_item(playlist["id"], {"work_id": GUARNIERI_2, "recording_id": "rec:local:old", "title": "x"})
    # Saved by the listener long before the import: stays.
    beethoven = cat.get_work("work:beethoven-symphony-5", live_fallback=False)
    store.save_item("work", beethoven)
    with store._get_connection() as conn:
        conn.execute("UPDATE saved_works SET saved_at = ? WHERE work_id = ?", (time.time() - 3600, beethoven["id"]))

    result = library.reconcile_soundsible_import(cat, user_id=uid, store=store)
    assert result["status"] == "reidentified"

    snap = store.get_library_snapshot()
    assert {w["id"] for w in snap["works"]} == {SHOSTAKOVICH_2, "work:beethoven-symphony-5"}
    assert "composer:camargo-guarnieri" not in {c["id"] for c in snap["composers"]}
    (recording,) = snap["recordings"]
    assert recording["work_id"] == SHOSTAKOVICH_2
    assert recording["identification_version"] == identification.IDENTIFICATION_VERSION
    assert [m["position"] for m in recording["movements"]] == [2]
    (item,) = store.list_playlists()[0]["items"]
    assert item["work_id"] == SHOSTAKOVICH_2 and item["recording_id"] == recording["id"]

    # Decided once: the next read changes nothing.
    assert library.reconcile_soundsible_import(cat, user_id=uid, store=store)["status"] == "current"
    assert json.loads(json.dumps(store.get_library_snapshot()["recordings"]))[0]["id"] == recording["id"]
    library.close_classic_library_stores()
    cat.close()


def test_reidentifying_an_import_keeps_works_the_listener_removed_out(isolated_runtime):
    uid = "classic-reimport-removed"
    user_db(uid).replace_library(LibraryMetadata(
        version=1,
        tracks=[_track("t-shos", "Shostakovich - Piano Concerto No. 2: II. Andante")],
        playlists={},
        settings={},
    ))
    cat = catalogue.get_catalogue_store()
    store = library.get_classic_library_store(uid)
    # The import saved Guarnieri's concerto and the listener removed the work afterwards,
    # keeping the recording.
    store.save_item("recording", {
        "id": "rec:local:old", "work_id": GUARNIERI_2, "source": "local", "completeness": "local",
        "movements": [{"position": 2, "title": "Shostakovich - Piano Concerto No. 2: II. Andante",
                       "track_id": "t-shos", "source": "local"}],
    })

    assert library.reconcile_soundsible_import(cat, user_id=uid, store=store)["status"] == "reidentified"

    snap = store.get_library_snapshot()
    assert snap["works"] == [] and snap["composers"] == []
    (recording,) = snap["recordings"]
    assert recording["work_id"] == SHOSTAKOVICH_2
    library.close_classic_library_stores()
    cat.close()
