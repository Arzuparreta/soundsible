"""Cross-surface provider and identity regressions from the catalog audit."""

from concurrent.futures import ThreadPoolExecutor
from threading import Event
from unittest.mock import Mock

from shared import catalog_resolution, deezer_catalog, related_work

from shared.main.catalog import profiles as catalog_profiles, search as catalog_search
from shared.main.listening import discovery_graph_store, music_candidates
from shared.main.routes import catalog
from shared.database import DatabaseManager
from shared.deezer_catalog import catalog_item
from shared.downloader.youtube import search as youtube
from shared.downloader.youtube.ytdlp import Cookies
from shared.providers import deezer
from shared.memo import Memo


def test_one_query_is_rescored_for_two_recordings(tmp_path):
    db = DatabaseManager(str(tmp_path / "instance.db"))
    first_entered, release = Event(), Event()
    rows = [
        {"id": "abcdefghijk", "title": "Song", "channel": "Artist", "duration": 210},
        {"id": "bcdefghijkl", "title": "Song", "channel": "Artist", "duration": 250},
    ]

    def fetch(artist, title, size):
        first_entered.set()
        assert release.wait(5)
        return rows

    provider = Mock(side_effect=fetch)
    with ThreadPoolExecutor(2) as pool:
        first = pool.submit(catalog_resolution.resolve_upload, provider, "Artist", "Song", 210, db=db)
        assert first_entered.wait(5)
        second = pool.submit(catalog_resolution.resolve_upload, provider, "Artist", "Song", 250, db=db)
        release.set()
        assert first.result()[0]["id"] == rows[0]["id"]
        assert second.result()[0]["id"] == rows[1]["id"]
    provider.assert_called_once_with("Artist", "Song", 8)
    assert db.get_cached_resolution("Artist", "Song") is None


def test_generated_playback_resolves_the_recording_and_keeps_discovery_provenance(monkeypatch):
    refs = {"deezer_id": "100", "isrc": "USAAA0000001", "deezer_album_id": "200"}
    row = music_candidates.item_from_feed({
        "id": "first", "artist": "Artist", "title": "Song", "duration": 188,
        "artist_is_channel": False, "source_title": "Artist - Song (Lyrics)",
        "source_artist": "A lyric uploader", "youtube_id": "abcdefghijk",
        "recording_ambiguous": True, "external_ids": refs, "recommendation_identity": "music:deezer:100",
    }, pool="related")
    downloader = Mock()
    monkeypatch.setattr(music_candidates, "engine_api", lambda: {"get_downloader": downloader})
    resolve = Mock(return_value=({
        "id": "bcdefghijkl", "title": "Artist - Song (Official Audio)", "channel": "Artist",
        "confidence": 1.0,
    }, []))
    monkeypatch.setattr(catalog_resolution, "resolve_candidates", resolve)

    planned = music_candidates.resolve_generated_playback(row, None)

    resolve.assert_called_once_with(downloader, "Artist", "Song", 188,
                                    external_ids={**refs, "youtube_id": "abcdefghijk"}, recording_ambiguous=True)
    assert planned["youtube_id"] == "bcdefghijkl"
    assert planned["discovery_youtube_id"] == "abcdefghijk"
    assert planned["recommendation_identity"] == "music:deezer:100"


def test_plain_youtube_search_is_shared_across_cohort_sizes(monkeypatch):
    monkeypatch.setattr(youtube, "_search_results", Memo(ttl_sec=10))
    rows = [{"id": f"video{index:06}", "title": "Song", "channel": "Artist"} for index in range(25)]
    extract = Mock(return_value=rows)
    monkeypatch.setattr(youtube, "search_youtube", extract)
    cookies = Cookies()

    shallow = youtube.search_cached("Song Artist", cookies, 8, False, False)
    shallow[0]["title"] = "Client annotation"
    full = youtube.search_cached("Song Artist", cookies, 25, False, False)

    assert full == rows
    assert len(shallow) == 8
    extract.assert_called_once_with("Song Artist", cookies, max_results=25, use_ytmusic=False, enrich_missing=False)


def test_partial_legacy_mix_cannot_satisfy_deeper_consumers(tmp_path, monkeypatch):
    db = DatabaseManager(str(tmp_path / "instance.db"))
    monkeypatch.setattr(related_work, "instance_db", lambda: db)
    seed = "abcdefghijk"
    db.set_related_mix(seed, [{"id": "short"}])
    downloader = Mock()
    downloader.return_value.downloader.get_related_videos.return_value = [{"id": "whole"}, {"id": "more"}]

    assert related_work.cached(seed, min_coverage=1) == [{"id": "short"}]
    assert related_work.cached_many([seed], min_coverage=25) == {}
    assert related_work.get(seed, downloader, min_coverage=25) == [{"id": "whole"}, {"id": "more"}]
    assert related_work.cached_many([seed], min_coverage=50) == {seed: [{"id": "whole"}, {"id": "more"}]}
    assert related_work.get(seed, downloader, min_coverage=50) == [{"id": "whole"}, {"id": "more"}]
    downloader.return_value.downloader.get_related_videos.assert_called_once_with(seed, max_results=50, enrich=False)


def test_related_artists_share_ordered_evidence_before_graph_projection(tmp_path, monkeypatch):
    db = DatabaseManager(str(tmp_path / "instance.db"))
    monkeypatch.setattr(deezer_catalog, "instance_db", lambda: db)
    monkeypatch.setattr(discovery_graph_store, "instance_db", lambda: db)
    source = discovery_graph_store.resolve_artist_node("Seed", deezer_id="42")
    rows = [
        {"id": 318620741, "name": "Kase.O", "nb_fan": 120},
        {"id": 903, "name": "Other artist", "nb_fan": 700},
    ]
    provider = Mock(return_value=rows)
    monkeypatch.setattr(deezer, "related_artists", provider)

    assert discovery_graph_store.sync_related_artists([source]) is False
    assert [row["id"] for row in discovery_graph_store.related_artist_rows("42", 10)] == ["346661", "903"]
    assert [(row["deezer_id"], row["nb_fans"]) for row in deezer_catalog.related_artists("42")] == [
        ("318620741", 120), ("903", 700),
    ]
    provider.assert_called_once_with("42", 20, timeout=5.0)

    # A wider request cannot be served by a short result from a smaller acquisition.
    assert deezer_catalog.related_artist_evidence("42", 30) == rows
    assert deezer_catalog.related_artist_evidence("42", 50) == rows
    assert [call.args for call in provider.call_args_list] == [("42", 20), ("42", 50)]


def test_kase_discography_combines_only_independently_attributed_profiles(tmp_path, monkeypatch):
    db = DatabaseManager(str(tmp_path / "instance.db"))
    monkeypatch.setattr(discovery_graph_store, "instance_db", lambda: db)
    releases = {
        "346661": {"id": 714433281, "title": "El Círculo", "release_date": "2016-09-23"},
        "318620741": {"id": 1000589291, "title": "Camisa de Fuerza", "release_date": "2026-06-19"},
    }
    provider = Mock(side_effect=lambda artist_id, **kwargs: {"data": [releases[artist_id]]})
    monkeypatch.setattr(deezer, "artist_releases", provider)

    first = discovery_graph_store.load_artist_discography("318620741")
    assert [row["title"] for row in first] == ["El Círculo", "Camisa de Fuerza"]
    assert discovery_graph_store.load_artist_discography("346661") == first
    assert [call.args[0] for call in provider.call_args_list] == ["346661", "318620741"]


def test_ambiguous_search_preserves_both_recordings_without_hiding_homonyms(monkeypatch):
    artists = ((346661, "Kase.O"), (318620741, "Kase.o"), (69276732, "Kase. O"))
    rows = [
        {"id": index, "title": name, "artist": {"id": aid, "name": name}, "album": {"id": index}}
        for index, (aid, name) in enumerate(artists, 1)
    ]
    rows += [
        {"id": track_id, "title": "Mazas y Catapultas", "duration": duration,
         "artist": {"id": 346661, "name": "Kase.O"}, "album": {"id": album_id, "title": album}}
        for track_id, duration, album_id, album in [
            (3237818171, 211, 714433281, "El Círculo"),
            (3237850271, 210, 714440491, "Mazas y Catapultas"),
        ]
    ]
    monkeypatch.setattr(deezer, "search_tracks", lambda *args, **kwargs: rows)
    items = catalog_search._deezer_search("Kase.O", 25)
    for item in items:
        item["_rank"] = 1
    survivors = catalog_search.collapse_duplicates(items)
    artist_rows = [item for item in survivors if item["type"] == "artist"]
    assert len(artist_rows) == 2
    assert {"deezer:artist:346661", "deezer:artist:318620741"} == {
        identity for item in artist_rows for identity in (item["id"], *item.get("alternates", []))
        if identity != "deezer:artist:69276732"
    }
    recordings = [item for item in survivors if item["title"] == "Mazas y Catapultas" and item["type"] == "track"]
    assert {item["id"] for item in recordings} == {"deezer:track:3237818171", "deezer:track:3237850271"}
    assert all(item["recording_ambiguous"] for item in recordings)


def test_conflicting_isrcs_cannot_gain_an_owned_match_from_a_name_only_row():
    def row(id_, source, ids, track_id=None):
        result = catalog_item(
            item_id=id_, item_type="library_track" if track_id else "track", source=source,
            title="Song", artist="Artist", duration=210, external_ids=ids, track_id=track_id,
        )
        return {**result, "_rank": 1}

    rows = [
        row("a", "deezer", {"deezer_id": "1", "isrc": "AAA"}),
        row("b", "deezer", {"deezer_id": "2", "isrc": "BBB"}),
        row("library", "library", {}, track_id="track1"),
    ]
    assert len(catalog_search.collapse_duplicates(rows)) == 3


def test_album_resolution_does_not_substitute_another_title_or_artist(monkeypatch):
    monkeypatch.setattr(deezer, "search_albums", lambda query: [
        {"id": 714433281, "title": "El Círculo", "artist": {"name": "Kase.O"}},
        {"id": 1, "title": "Camisa de Fuerza", "artist": {"name": "Tribute"}},
        {"id": 2, "title": "Camisa de Fuerza (Instrumental)", "artist": {"name": "Kase.O"}},
    ])
    assert catalog_profiles._resolve_album_deezer_id("Camisa de Fuerza", "Kase.O") is None


def test_ambiguous_recording_requires_evidence_specific_to_the_cut(monkeypatch):
    named = {
        "id": "abcdefghijk", "title": "Mazas y Catapultas (con Rozalén)", "channel": "Kase.O", "duration": 210,
    }
    unmarked = {"id": "bcdefghijkl", "title": "Mazas y Catapultas", "channel": "Kase.O", "duration": 211}
    monkeypatch.setattr(deezer, "track", lambda id_: {
        "title": "Mazas y Catapultas", "artist": {"name": "Kase.O"},
        "contributors": [{"name": "Kase.O"}, {"name": "Rozalén"}],
    })
    args = ({"deezer_id": "3237850271"}, "Kase.O", "Mazas y Catapultas", 210, unmarked)
    best, _ = catalog_resolution._assess_recording_variant(*args, [named, unmarked])
    assert best["id"] == named["id"]
    needs_review, _ = catalog_resolution._assess_recording_variant(*args, [unmarked])
    assert needs_review["confidence_reason"] == "ambiguous_recording"


def test_named_release_can_use_a_reviewed_artist_id_and_reject_a_homonym(monkeypatch):
    monkeypatch.setattr(deezer, "search_albums", lambda query: [
        {"id": 1000589291, "title": "Camisa de Fuerza", "artist": {"id": 318620741, "name": "Kase.o"}},
        {"id": 19, "title": "Camisa de Fuerza", "artist": {"id": 29, "name": "Kase.O"}},
    ])
    assert catalog_profiles._resolve_album_deezer_id("Camisa de Fuerza", "Kase.O") is None
    assert catalog_profiles._resolve_album_deezer_id("Camisa de Fuerza", "Kase.O", "346661") == "1000589291"


def test_catalog_conflict_is_available_to_resolvers_outside_search(tmp_path, monkeypatch):
    from shared import deezer_catalog

    monkeypatch.setattr(deezer_catalog, "_ambiguous_recordings", Memo(ttl_sec=10))
    db = DatabaseManager(str(tmp_path / "instance.db"))
    rows = [
        catalog_item(item_id=f"deezer:track:{track_id}", item_type="track", source="deezer",
                     title="Mazas y Catapultas", artist="Kase.O", duration=210,
                     external_ids={"deezer_id": track_id, "isrc": isrc})
        for track_id, isrc in [("3237818171", "ES6081641210"), ("3237850271", "ES6081841601")]
    ]
    deezer_catalog.annotate_recording_variants(rows)
    monkeypatch.setattr(deezer, "track", lambda id_: {})
    provider = Mock(return_value=[{
        "id": "abcdefghijk", "title": "Mazas y Catapultas", "channel": "Kase.O", "duration": 210,
    }])

    best, _ = catalog_resolution.resolve_upload(
        provider, "Kase.O", "Mazas y Catapultas", 210, db=db, external_ids=rows[1]["external_ids"],
    )

    assert best["confidence_reason"] == "ambiguous_recording"


def test_winning_search_row_keeps_unique_recording_evidence():
    deezer_row = catalog_item(
        item_id="deezer:track:12", item_type="track", source="deezer", title="Song", artist="Artist",
        external_ids={"deezer_id": "12", "isrc": "ES6081641210"},
    )
    library = catalog_item(
        item_id="library:track:42", item_type="library_track", source="library", title="Song", artist="Artist",
        track_id="42",
    )
    deezer_row["_rank"] = 1
    library["_rank"] = 2

    assert catalog_search.collapse_duplicates([deezer_row, library]) == [library]
    assert library["external_ids"] == {"deezer_id": "12", "isrc": "ES6081641210"}
