import importlib.util
import sys
import threading
import time
from dataclasses import replace
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import MagicMock

import pytest
from flask import Flask

from shared.memo import Memo
from shared.collection.models import LibraryMetadata, Track
from shared.runtime import RuntimeConfig, configure_runtime, reset_runtime
from shared.text_utils import fold_text
import shared.main.catalog.profiles as catalog_profiles
import shared.main.catalog.search as catalog_search
from shared.main.catalog import provider_rows
from shared.providers import musicbrainz

_ROOT = Path(__file__).resolve().parents[1]
_SPEC = importlib.util.spec_from_file_location("catalog_routes_under_test", _ROOT / "shared/main/routes/catalog.py")
catalog_routes = importlib.util.module_from_spec(_SPEC)
sys.modules["catalog_routes_under_test"] = catalog_routes
_SPEC.loader.exec_module(catalog_routes)
catalog_bp = catalog_routes.catalog_bp
RECORDING_MBID = "b1a9c0e9-d987-4042-ae91-78d6a3267d69"


def _make_runtime(tmp_path) -> RuntimeConfig:
    runtime = RuntimeConfig(
        host="127.0.0.1",
        port=5005,
        config_dir=(tmp_path / "cfg").resolve(),
        data_dir=(tmp_path / "data").resolve(),
        cache_dir=(tmp_path / "cache").resolve(),
        log_dir=(tmp_path / "logs").resolve(),
        music_dir=(tmp_path / "music").resolve(),
        ui_dist=None,
        owner_token_file=None,
        lan_enabled=False,
        advanced_mode=False,
    )
    configure_runtime(runtime)
    for path in (runtime.config_dir, runtime.data_dir, runtime.cache_dir, runtime.log_dir, runtime.music_dir):
        path.mkdir(parents=True, exist_ok=True)
    return runtime


def _make_app():
    app = Flask(__name__)
    app.register_blueprint(catalog_bp)
    return app


class _FakeLibrary:
    def __init__(self, metadata):
        self.metadata = metadata

    def refresh_if_stale(self):
        return None


def _track(track_id: str, title: str, artist: str) -> Track:
    return Track(
        id=track_id,
        title=title,
        artist=artist,
        album="Album",
        duration=180,
        file_hash=f"hash-{track_id}",
        original_filename=f"{track_id}.mp3",
        file_size=1000,
        bitrate=320,
        format="mp3",
        youtube_id=f"yt{track_id}".ljust(11, "0")[:11],
    )


def _fake_api(metadata):
    queue = MagicMock()
    queue.is_processing = False
    queue.add.return_value = {"id": "q-1"}
    return {
        "get_library": MagicMock(return_value=_FakeLibrary(metadata)),
        "get_downloader": MagicMock(),
        "user_id": "testuser",
        "queue_manager_dl": queue,
        "start_downloader_pump": MagicMock(),
        "parse_intake_item": lambda item: ({**item, "output_dir": None}, None),
    }


@pytest.fixture(autouse=True)
def _reset(tmp_path, monkeypatch):
    reset_runtime()
    _make_runtime(tmp_path)
    catalog_search.artist_memo.clear()
    catalog_search.album_memo.clear()
    yield
    catalog_search.artist_memo.clear()
    catalog_search.album_memo.clear()
    reset_runtime()


_REAL_ALBUM_SEARCH = catalog_search._deezer_album_search


@pytest.fixture(autouse=True)
def no_album_search(monkeypatch):
    """Deezer's album search is a provider of its own; a test that wants it
    stubs it, and no test reaches Deezer."""
    monkeypatch.setattr(catalog_search, "_deezer_album_search", lambda q, limit: [])


def test_catalog_search_combines_local_deezer_and_sections(monkeypatch):
    metadata = LibraryMetadata(version=1, tracks=[_track("local-1", "Rosalia Local", "Rosalia")], playlists={}, settings={})
    monkeypatch.setattr(catalog_search, "engine_api", lambda: _fake_api(metadata))
    monkeypatch.setattr(
        catalog_search,
        "_deezer_search",
        lambda q, limit: [
            catalog_search.catalog_item(
                item_id="deezer:track:10",
                item_type="track",
                source="deezer",
                title="Rosalia Global",
                subtitle="Rosalia",
                artist="Rosalia",
                external_ids={"deezer_id": "10"},
                popularity=900000,
            )
        ],
    )
    monkeypatch.setattr(catalog_search, "_musicbrainz_search", lambda q, limit: [])

    body = _make_app().test_client().get("/api/catalog/search?q=rosalia").get_json()

    assert body["cached"] is False
    assert body["items"][0]["type"] == "artist"
    assert any(item["type"] == "library_track" for item in body["items"])
    assert any(item["id"] == "deezer:track:10" for item in body["items"])
    assert body["sections"][0]["id"] == "top"
    assert any(section["id"] == "songs" for section in body["sections"])


def test_catalog_search_returns_partial_failures(monkeypatch):
    metadata = LibraryMetadata(version=1, tracks=[], playlists={}, settings={})
    monkeypatch.setattr(catalog_search, "engine_api", lambda: _fake_api(metadata))
    monkeypatch.setattr(catalog_search, "_deezer_search", lambda q, limit: (_ for _ in ()).throw(RuntimeError("down")))
    monkeypatch.setattr(catalog_search, "_musicbrainz_search", lambda q, limit: [])

    body = _make_app().test_client().get("/api/catalog/search?q=queen").get_json()

    assert body["items"] == []
    assert body["partial_failures"] == [{"source": "deezer", "error": "down"}]


def test_catalog_search_uses_public_creator_consensus_without_hiding_literal_results(monkeypatch):
    metadata = LibraryMetadata(version=1, tracks=[], playlists={}, settings={})
    monkeypatch.setattr(catalog_search, "engine_api", lambda: _fake_api(metadata))
    monkeypatch.setattr(
        catalog_search,
        "_deezer_search",
        lambda q, limit: [
            catalog_search.catalog_item(
                item_id="deezer:track:literal",
                item_type="track",
                source="deezer",
                title="Fari",
                artist="Literal Artist",
            )
        ],
    )
    monkeypatch.setattr(catalog_search, "_musicbrainz_search", lambda q, limit: [])
    monkeypatch.setattr(
        catalog_search,
        "_youtube_search",
        lambda q, limit: [
            catalog_search.catalog_item(
                item_id=f"youtube:track:{i}",
                item_type="track",
                source="youtube",
                title=title,
                artist="El Fary",
                raw={"id": str(i), "title": title, "artist": "El Fary"},
            )
            for i, title in enumerate(("El Toro Guapo", "La Mandanga", "Apatrullando la Ciudad"))
        ],
    )

    body = _make_app().test_client().get("/api/catalog/search?q=fari").get_json()

    assert body["interpreted_as"] == "El Fary"
    assert body["items"][0]["artist"] == "El Fary"
    assert any(item["id"] == "deezer:track:literal" for item in body["items"])


def test_catalog_rank_never_uses_library_ownership_for_ties():
    public = catalog_search.catalog_item(
        item_id="deezer:track:1",
        item_type="track",
        source="deezer",
        title="Neutral Song",
        artist="Neutral Artist",
        in_library=False,
    )
    owned = {**public, "action_state": {**public["action_state"], "in_library": True}}

    assert catalog_search._rank(public, "neutral song", 0) == catalog_search._rank(
        owned,
        "neutral song",
        0,
    )


def test_popularity_is_neutral_for_every_source_that_publishes_no_metric():
    """A library row and a MusicBrainz artist row are treated identically.

    The neutral midpoint keys off "this cohort has no popularity signal", never
    off ownership — otherwise the term would smuggle a library boost (or penalty)
    back into a ranking that is contractually query-only.
    """
    rows = [
        catalog_search.catalog_item(
            item_id="library:track:1", item_type="library_track", source="library",
            title="Song", artist="Artist", in_library=True,
        ),
        catalog_search.catalog_item(
            item_id="mb:artist:1", item_type="artist", source="musicbrainz", title="Artist",
        ),
        catalog_search.catalog_item(
            item_id="deezer:track:1", item_type="track", source="deezer",
            title="Song", artist="Artist", popularity=900000,
        ),
        catalog_search.catalog_item(
            item_id="deezer:track:2", item_type="track", source="deezer",
            title="Song", artist="Artist", popularity=10,
        ),
    ]

    scores = catalog_search._popularity_scores(rows)

    assert scores["library:track:1"] == scores["mb:artist:1"] == catalog_search._POPULARITY_NEUTRAL
    assert scores["deezer:track:1"] == catalog_search._POPULARITY_MAX
    assert scores["deezer:track:2"] == 0.0


def test_popularity_gives_equal_raw_values_equal_scores():
    rows = [
        catalog_search.catalog_item(
            item_id=f"deezer:track:{i}", item_type="track", source="deezer",
            title="Song", artist="Artist", popularity=pop,
        )
        for i, pop in enumerate((500, 500, 1))
    ]

    scores = catalog_search._popularity_scores(rows)

    assert scores["deezer:track:0"] == scores["deezer:track:1"]
    assert scores["deezer:track:0"] > scores["deezer:track:2"]


def test_title_score_prefers_the_title_the_query_nearly_fills():
    q, tokens = "radio", frozenset({"radio"})

    def score(title):
        return catalog_search.text_score(
            q, tokens, title,
            catalog_search._TITLE_EXACT, catalog_search._TITLE_PREFIX, catalog_search._TITLE_CONTAINS,
            apply_coverage=True,
        )

    assert score("Radio") == catalog_search._TITLE_EXACT
    assert score("Radio") > score("Radiohead") > score("Radiohead - Creep Forever And Ever")
    # Provider boilerplate must not manufacture a penalty.
    assert score("Radiohead (Official Video) [HD]") == score("Radiohead")


def test_text_score_folds_accents_and_accepts_reordered_tokens():
    def score(query, title):
        return catalog_search.text_score(
            fold_text(query),
            frozenset(catalog_search.match_tokens(query)),
            title,
            catalog_search._TITLE_EXACT, catalog_search._TITLE_PREFIX, catalog_search._TITLE_CONTAINS,
            apply_coverage=False,
        )

    assert score("jose", "José") == catalog_search._TITLE_EXACT
    assert score("rainbows in", "In Rainbows") == catalog_search._TITLE_CONTAINS
    assert score("nothing alike", "In Rainbows") == 0.0


def _entity_search(monkeypatch, *, deezer=(), deezer_albums=(), musicbrainz=(), youtube=(), tracks=()):
    metadata = LibraryMetadata(version=1, tracks=list(tracks), playlists={}, settings={})
    monkeypatch.setattr(catalog_search, "engine_api", lambda: _fake_api(metadata))
    monkeypatch.setattr(catalog_search, "_deezer_search", lambda q, limit: list(deezer))
    monkeypatch.setattr(catalog_search, "_deezer_album_search", lambda q, limit: list(deezer_albums))
    monkeypatch.setattr(catalog_search, "_musicbrainz_search", lambda q, limit: list(musicbrainz))
    monkeypatch.setattr(catalog_search, "_youtube_search", lambda q, limit: list(youtube))
    return lambda query: _make_app().test_client().get(f"/api/catalog/search?q={query}").get_json()


def _deezer_artist_rows(name: str, songs: list[str]) -> list[dict]:
    rows = [
        catalog_search.catalog_item(
            item_id=f"deezer:artist:{name}", item_type="artist", source="deezer",
            title=name, subtitle="Artist", artist=name,
            external_ids={"deezer_artist_id": name},
        )
    ]
    rows += [
        catalog_search.catalog_item(
            item_id=f"deezer:track:{i}", item_type="track", source="deezer",
            title=title, subtitle=name, artist=name, album="Some Album",
            popularity=900000 - i, external_ids={"deezer_id": str(i)},
        )
        for i, title in enumerate(songs)
    ]
    return rows


def test_artist_name_query_leads_with_the_artist_not_their_songs(monkeypatch):
    """The complaint this whole rewrite exists for.

    Under the old scoring a YouTube row for `Radiohead - Creep` tied the artist
    row exactly — 70 (title prefix) + 48 (artist exact) + 12 + **25** = 155 for
    the song, 100 + 48 + 7 + **0** = 155 for the artist — and the merge order
    broke the tie in the song's favour.
    """
    songs = ["Creep", "Karma Police", "No Surprises", "Nude", "Bodysnatchers"]
    search = _entity_search(
        monkeypatch,
        deezer=[
            *_deezer_artist_rows("Radiohead", songs),
            catalog_search.catalog_item(
                item_id="deezer:artist:tribute", item_type="artist", source="deezer",
                title="Radiohead Tribute Band", subtitle="Artist", artist="Radiohead Tribute Band",
                external_ids={"deezer_artist_id": "tribute"},
            ),
        ],
        youtube=[
            catalog_search.catalog_item(
                item_id=f"youtube:track:{i}", item_type="track", source="youtube",
                title=f"Radiohead - {title} (Official Video)", subtitle="Radiohead",
                artist="Radiohead", popularity=50_000_000,
                external_ids={"youtube_id": f"yt{i}"}, playable=True,
            )
            for i, title in enumerate(songs)
        ],
    )

    body = search("radiohead")

    assert body["items"][0]["type"] == "artist"
    assert body["top_result"] == "deezer:artist:Radiohead"
    assert body["sections"][0]["id"] == "top"
    # The artist that *is* the answer becomes the hero card, so what is left in
    # the Artists rail is tribute acts — songs deserve to come first. The rail
    # only outranks songs when the query names something the hero did not take,
    # which is what the album test covers.
    assert [s["id"] for s in body["sections"][1:3]] == ["songs", "artists"]
    assert body["sections"][2]["item_ids"] == ["deezer:artist:tribute"]


def test_song_title_query_leads_with_songs(monkeypatch):
    search = _entity_search(
        monkeypatch,
        deezer=[
            catalog_search.catalog_item(
                item_id="deezer:track:1", item_type="track", source="deezer",
                title="Karma Police", subtitle="Radiohead", artist="Radiohead",
                duration=261, popularity=900000, external_ids={"deezer_id": "1"},
            ),
            catalog_search.catalog_item(
                item_id="deezer:track:2", item_type="track", source="deezer",
                title="Karma Police (Live In Praha)", subtitle="Radiohead", artist="Radiohead",
                duration=300, popularity=1000, external_ids={"deezer_id": "2"},
            ),
            catalog_search.catalog_item(
                item_id="deezer:artist:1", item_type="artist", source="deezer",
                title="Radiohead", subtitle="Artist", artist="Radiohead",
                external_ids={"deezer_artist_id": "1"},
            ),
        ],
    )

    body = search("karma%20police")

    assert body["top_result"] == "deezer:track:1"
    assert [s["id"] for s in body["sections"][:2]] == ["top", "songs"]


def test_album_name_query_leads_with_the_album(monkeypatch):
    search = _entity_search(
        monkeypatch,
        deezer=[
            catalog_search.catalog_item(
                item_id="deezer:album:1", item_type="album", source="deezer",
                title="In Rainbows", subtitle="Radiohead", artist="Radiohead", album="In Rainbows",
                external_ids={"deezer_album_id": "1"},
            ),
            catalog_search.catalog_item(
                item_id="deezer:album:2", item_type="album", source="deezer",
                title="In Rainbows Disk 2", subtitle="Radiohead", artist="Radiohead",
                album="In Rainbows Disk 2", external_ids={"deezer_album_id": "2"},
            ),
            *[
                catalog_search.catalog_item(
                    item_id=f"deezer:track:{i}", item_type="track", source="deezer",
                    title=title, subtitle="Radiohead", artist="Radiohead", album="In Rainbows",
                    popularity=900000, external_ids={"deezer_id": str(i)},
                )
                for i, title in enumerate(("15 Step", "Bodysnatchers", "Nude", "Reckoner"))
            ],
        ],
    )

    body = search("in%20rainbows")

    assert body["top_result"] == "deezer:album:1"
    assert [s["id"] for s in body["sections"][:2]] == ["top", "albums"]


def test_no_top_result_when_nothing_matches_confidently(monkeypatch):
    """Better no hero card than a wrong one — it is the biggest target on the page."""
    search = _entity_search(
        monkeypatch,
        deezer=[
            catalog_search.catalog_item(
                item_id="deezer:track:1", item_type="track", source="deezer",
                title="Something Else Entirely", subtitle="Another Band", artist="Another Band",
                external_ids={"deezer_id": "1"},
            )
        ],
    )

    body = search("qwertzuiop")

    assert body["top_result"] is None
    assert all(section["id"] != "top" for section in body["sections"])


def test_no_top_result_when_a_type_boost_alone_decided_the_winner(monkeypatch):
    """An album and an artist both named exactly the query is not evidence."""
    search = _entity_search(
        monkeypatch,
        deezer=[
            catalog_search.catalog_item(
                item_id="deezer:artist:1", item_type="artist", source="deezer",
                title="Ambiguous", subtitle="Artist", artist="Ambiguous",
                external_ids={"deezer_artist_id": "1"},
            ),
            catalog_search.catalog_item(
                item_id="deezer:album:1", item_type="album", source="deezer",
                title="Ambiguous", subtitle="Ambiguous", artist="Ambiguous", album="Ambiguous",
                external_ids={"deezer_album_id": "1"},
            ),
        ],
    )

    body = search("ambiguous")

    assert body["top_result"] is None


def _deezer_song(i, title, artist, rank, *, album_id="", artist_id=""):
    raw = {"deezer_id": str(i)}
    if album_id:
        raw["deezer_album_id"] = album_id
    if artist_id:
        raw["deezer_artist_id"] = artist_id
    return catalog_search.catalog_item(
        item_id=f"deezer:track:{i}", item_type="track", source="deezer",
        title=title, subtitle=artist, artist=artist, popularity=rank,
        external_ids={"deezer_id": str(i)}, raw=raw,
    )


def test_the_listened_original_leads_over_a_tribute_act_of_its_name(monkeypatch):
    """Measured on Deezer and MusicBrainz for "bohemian rhapsody": the text
    alone put a band called Bohemian Rhapsody above Queen."""
    search = _entity_search(
        monkeypatch,
        deezer=[
            catalog_search.catalog_item(
                item_id="deezer:artist:tribute", item_type="artist", source="deezer",
                title="Bohemian Rhapsody", subtitle="Artist", artist="Bohemian Rhapsody",
                external_ids={"deezer_artist_id": "tribute"},
            ),
            _deezer_song(1, "Bohemian Rhapsody", "Queen", 958949, artist_id="queen"),
            _deezer_song(2, "Somebody to Love", "Bohemian Rhapsody", 1200, artist_id="tribute"),
        ],
    )

    body = search("bohemian%20rhapsody")

    assert body["top_result"] == "deezer:track:1"


def test_an_album_leads_with_the_listening_of_its_songs_over_an_unheard_exact_recording(monkeypatch):
    """For "ok computer" a MusicBrainz recording by that title, heard by almost
    nobody, led; the record is what its songs in the same answer show."""
    search = _entity_search(
        monkeypatch,
        deezer=[
            catalog_search.catalog_item(
                item_id="deezer:album:ok", item_type="album", source="deezer",
                title="OK Computer", subtitle="Radiohead", artist="Radiohead", album="OK Computer",
                external_ids={"deezer_album_id": "ok"},
            ),
            _deezer_song(1, "Paranoid Android", "Radiohead", 928986, album_id="ok"),
        ],
        musicbrainz=[
            catalog_search.catalog_item(
                item_id="musicbrainz:track:x", item_type="track", source="musicbrainz",
                title="ok computer", subtitle="Geai Florè", artist="Geai Florè",
                external_ids={"musicbrainz_recording_id": "x"},
            ),
        ],
    )

    body = search("ok%20computer")

    assert body["top_result"] == "deezer:album:ok"


def test_the_best_song_not_the_sum_says_how_listened_a_collection_is(monkeypatch):
    """Twenty quiet covers do not outweigh one record people play."""
    covers = [_deezer_song(10 + i, f"Kind of Blue {i}", "Cover Band", 5000, artist_id="covers") for i in range(20)]
    search = _entity_search(
        monkeypatch,
        deezer=[
            catalog_search.catalog_item(
                item_id="deezer:artist:covers", item_type="artist", source="deezer",
                title="Kind of Blue", subtitle="Artist", artist="Kind of Blue",
                external_ids={"deezer_artist_id": "covers"},
            ),
            catalog_search.catalog_item(
                item_id="deezer:album:miles", item_type="album", source="deezer",
                title="Kind of Blue", subtitle="Miles Davis", artist="Miles Davis", album="Kind of Blue",
                external_ids={"deezer_album_id": "miles"},
            ),
            _deezer_song(1, "So What", "Miles Davis", 700000, album_id="miles"),
            *covers,
        ],
    )

    body = search("kind%20of%20blue")

    assert body["top_result"] == "deezer:album:miles"


def test_the_record_deezer_names_leads_over_songs_that_only_carry_its_name(monkeypatch):
    """"The dark side of the moon": the song search found only songs titled
    after the record; the album search finds the record and how listened its
    songs are."""
    record = catalog_search.catalog_item(
        item_id="deezer:album:pf", item_type="album", source="deezer",
        title="The Dark Side of the Moon", subtitle="Pink Floyd", artist="Pink Floyd",
        album="The Dark Side of the Moon", external_ids={"deezer_album_id": "pf"},
    )
    record["_listened"] = 900000
    search = _entity_search(
        monkeypatch,
        deezer=[_deezer_song(1, "Dark Side of the Moon", "suisside", 452963)],
        deezer_albums=[record],
    )

    body = search("the%20dark%20side%20of%20the%20moon")

    assert body["top_result"] == "deezer:album:pf"


@pytest.mark.parametrize("quota_exceeded", [False, True])
def test_album_search_measures_only_the_best_matching_record(monkeypatch, quota_exceeded):
    calls = []

    def get(path, params=None, **kwargs):
        calls.append(path)
        if path == "search/album":
            return {"data": [
                {"id": 7, "title": "Something Else", "artist": {"id": 1, "name": "A"}},
                {"id": 9, "title": "Kind of Blue (Remastered)", "artist": {"id": 2, "name": "Miles Davis"}},
                {"id": 8, "title": "Kind Of Blue", "artist": {"id": 2, "name": "Miles Davis"}},
            ]}
        if quota_exceeded:
            raise catalog_search.deezer.DeezerQuotaError(path)
        return {"data": [{"rank": 700000}, {"rank": 12}]}

    monkeypatch.setattr(catalog_search.deezer, "get", get)
    albums = _REAL_ALBUM_SEARCH("kind of blue", 10)

    assert calls == ["search/album", "album/8/tracks"]
    assert [album.get("_listened") for album in albums] == [None, None, None if quota_exceeded else 700000]
    assert all(album["type"] == "album" for album in albums)


def test_musicbrainz_scores_are_match_quality_not_popularity(monkeypatch):
    class Response:
        def raise_for_status(self):
            return None

        def json(self):
            return {"recordings": [{
                "id": "0f9c5e8a-6c76-4d0c-bb1d-8f1b7c3a9a01", "title": "Song", "score": 100,
                "artist-credit": [{"name": "A", "artist": {"id": "a1", "name": "A"}}],
                "releases": [{"id": "r1", "title": "Record"}],
            }]}

    monkeypatch.setattr(musicbrainz, "session", lambda: SimpleNamespace(get=lambda *args, **kwargs: Response()))
    musicbrainz.clear_cache()
    rows = catalog_search._musicbrainz_search("song", 10)
    assert rows
    assert all(not row.get("popularity") for row in rows)


def test_listening_survives_the_collapse_into_the_owned_copy():
    owned = catalog_search.catalog_item(
        item_id="library:1", item_type="library_track", source="library",
        title="Teardrop", subtitle="Massive Attack", artist="Massive Attack", duration=330,
        external_ids={"deezer_id": "1"},
    )
    public = _deezer_song(1, "Teardrop", "Massive Attack", 800000)
    public["duration"] = 330
    ranked = catalog_search._dedupe([owned, public], "teardrop")
    assert len(ranked) == 1
    assert ranked[0]["_listened"] == 800000


def test_owned_song_collapses_with_its_public_copies_without_moving_up(monkeypatch):
    search = _entity_search(
        monkeypatch,
        tracks=[_track("local-1", "Karma Police", "Radiohead")],
        deezer=[
            catalog_search.catalog_item(
                item_id="deezer:track:1", item_type="track", source="deezer",
                title="Karma Police", subtitle="Radiohead", artist="Radiohead",
                duration=180, popularity=900000, external_ids={"deezer_id": "1"},
            )
        ],
    )

    body = search("karma%20police")
    songs = [item for item in body["items"] if item["type"] in ("track", "library_track")]

    assert len(songs) == 1, "the same recording must not be listed once per provider"
    assert songs[0]["action_state"]["in_library"] is True
    assert songs[0]["action_state"]["playable"] is True
    assert songs[0]["track_id"] == "local-1"


def test_a_different_cut_of_the_same_title_stays_separate(monkeypatch):
    """Twelve minutes of live version is not the three-minute studio take."""
    search = _entity_search(
        monkeypatch,
        tracks=[_track("local-1", "Karma Police", "Radiohead")],
        deezer=[
            catalog_search.catalog_item(
                item_id="deezer:track:1", item_type="track", source="deezer",
                title="Karma Police", subtitle="Radiohead", artist="Radiohead",
                duration=720, popularity=900000, external_ids={"deezer_id": "1"},
            )
        ],
    )

    body = search("karma%20police")
    songs = [item for item in body["items"] if item["type"] in ("track", "library_track")]

    assert len(songs) == 2


def test_ranking_is_identical_whatever_order_the_providers_finish_in(monkeypatch):
    rows = _deezer_artist_rows("Radiohead", ["Creep", "Nude", "Reckoner"])
    metadata = LibraryMetadata(version=1, tracks=[], playlists={}, settings={})
    monkeypatch.setattr(catalog_search, "engine_api", lambda: _fake_api(metadata))
    monkeypatch.setattr(catalog_search, "_musicbrainz_search", lambda q, limit: [])
    monkeypatch.setattr(catalog_search, "_youtube_search", lambda q, limit: [])

    orders = []
    for shuffled in (rows, list(reversed(rows))):
        provider_rows.store().clear()
        monkeypatch.setattr(catalog_search, "_deezer_search", lambda q, limit, r=shuffled: list(r))
        body = _make_app().test_client().get("/api/catalog/search?q=radiohead").get_json()
        orders.append([item["id"] for item in body["items"]])

    assert orders[0] == orders[1]


def test_local_catalog_finds_the_artist_behind_a_wall_of_their_own_songs(monkeypatch):
    """The old shared budget stopped scanning before ever reaching this row."""
    metadata = LibraryMetadata(
        version=1,
        tracks=[_track(f"t{i}", f"Song {i}", "Rosalia") for i in range(200)],
        playlists={},
        settings={},
    )
    monkeypatch.setattr(catalog_search, "engine_api", lambda: _fake_api(metadata))

    rows = catalog_search.local_catalog("rosalia", 30)

    assert any(row["type"] == "artist" and row["title"] == "Rosalia" for row in rows)


def test_local_catalog_does_not_match_across_field_boundaries(monkeypatch):
    """`"title artist album"` joined together used to match a query spanning two."""
    metadata = LibraryMetadata(
        version=1,
        tracks=[_track("t1", "Closer", "Nine Inch Nails")],
        playlists={},
        settings={},
    )
    monkeypatch.setattr(catalog_search, "engine_api", lambda: _fake_api(metadata))

    assert catalog_search.local_catalog("closer nine", 30) == []
    assert catalog_search.local_catalog("closer", 30)


def test_catalog_save_confirmed_video_queues_download(monkeypatch):
    metadata = LibraryMetadata(version=1, tracks=[], playlists={}, settings={})
    fake_api = _fake_api(metadata)
    monkeypatch.setattr(catalog_search, "engine_api", lambda: fake_api)

    res = _make_app().test_client().post(
        "/api/catalog/save",
        json={"artist": "Queen", "title": "Bohemian Rhapsody", "confirm_video_id": "abcdefghijk"},
    )

    body = res.get_json()
    assert res.status_code == 200
    assert body["status"] == "queued"
    assert body["video_id"] == "abcdefghijk"
    fake_api["queue_manager_dl"].add.assert_called_once()
    fake_api["start_downloader_pump"].assert_called_once()


def test_catalog_dedupe_keeps_one_unambiguous_recording_mbid():
    winner = catalog_search.catalog_item(
        item_id="deezer:track:1",
        item_type="track",
        source="deezer",
        title="A Song",
        artist="An Artist",
        external_ids={"deezer_id": "1"},
    )
    musicbrainz = catalog_search.catalog_item(
        item_id=f"musicbrainz:track:{RECORDING_MBID}",
        item_type="track",
        source="musicbrainz",
        title="A Song",
        artist="An Artist",
        external_ids={"musicbrainz_id": RECORDING_MBID.upper()},
    )

    catalog_search._merge_action_state(winner, [winner, musicbrainz])

    assert winner["external_ids"] == {
        "deezer_id": "1",
        "musicbrainz_id": RECORDING_MBID,
    }


def test_catalog_dedupe_drops_conflicting_recording_mbids():
    other_mbid = "ebf79ba5-085e-48d2-9eb8-2d992fbf0f6d"
    winner = catalog_search.catalog_item(
        item_id=f"musicbrainz:track:{RECORDING_MBID}",
        item_type="track",
        source="musicbrainz",
        title="A Song",
        artist="An Artist",
        external_ids={"musicbrainz_id": RECORDING_MBID},
    )
    conflicting = catalog_search.catalog_item(
        item_id=f"musicbrainz:track:{other_mbid}",
        item_type="track",
        source="musicbrainz",
        title="A Song",
        artist="An Artist",
        external_ids={"musicbrainz_id": other_mbid},
    )

    catalog_search._merge_action_state(winner, [winner, conflicting])

    assert "musicbrainz_id" not in winner["external_ids"]


def test_catalog_save_carries_a_normalized_recording_mbid_to_the_queue(monkeypatch):
    metadata = LibraryMetadata(version=1, tracks=[], playlists={}, settings={})
    fake_api = _fake_api(metadata)
    monkeypatch.setattr(catalog_search, "engine_api", lambda: fake_api)

    response = _make_app().test_client().post(
        "/api/catalog/save",
        json={
            "artist": "Queen",
            "title": "Bohemian Rhapsody",
            "confirm_video_id": "abcdefghijk",
            "catalog_item_id": f"musicbrainz:track:{RECORDING_MBID}",
            "source": "musicbrainz",
            "external_ids": {"musicbrainz_id": RECORDING_MBID.upper()},
        },
    )

    assert response.status_code == 200
    queued = fake_api["queue_manager_dl"].add.call_args.args[0]
    evidence = queued["metadata_evidence"]
    assert evidence["musicbrainz_id"] == RECORDING_MBID
    assert evidence["external_ids"]["musicbrainz_id"] == RECORDING_MBID


def test_catalog_save_ignores_an_invalid_recording_mbid(monkeypatch):
    metadata = LibraryMetadata(version=1, tracks=[], playlists={}, settings={})
    fake_api = _fake_api(metadata)
    monkeypatch.setattr(catalog_search, "engine_api", lambda: fake_api)

    response = _make_app().test_client().post(
        "/api/catalog/save",
        json={
            "artist": "Queen",
            "title": "Bohemian Rhapsody",
            "confirm_video_id": "abcdefghijk",
            "external_ids": {"musicbrainz_id": "not-an-mbid"},
        },
    )

    assert response.status_code == 200
    evidence = fake_api["queue_manager_dl"].add.call_args.args[0]["metadata_evidence"]
    assert "musicbrainz_id" not in evidence
    assert "musicbrainz_id" not in evidence["external_ids"]


def test_resolve_candidates_warms_preview_stream_cache_for_best_id(monkeypatch, tmp_path):
    """After catalog resolve picks a best video id, it queues that id's
    stream-URL resolution in the *background* so the click that follows finds it
    warm (or joins the extraction already running) instead of starting a second
    one. The resolve response itself must not block on that warm-up."""
    catalog_routes.catalog_resolution._resolutions.clear()
    metadata = LibraryMetadata(version=1, tracks=[], playlists={}, settings={})
    fake_api = _fake_api(metadata)
    fake_dl = MagicMock()
    fake_dl.downloader.search_match_candidates.return_value = [
        {
            "id": "abcdefghijk",
            "title": "Bohemian Rhapsody",
            "duration": 354,
            "thumbnail": "https://img.youtube.com/vi/abcdefghijk/mqdefault.jpg",
            "webpage_url": "https://www.youtube.com/watch?v=abcdefghijk",
            "channel": "Queen",
            "artist": "Queen",
        }
    ]
    fake_api["get_downloader"] = MagicMock(return_value=fake_dl)
    monkeypatch.setattr(catalog_search, "engine_api", lambda: fake_api)

    prefetched = []

    def fake_request_prefetch(video_ids, *, download, resolver, refresh_resolver=None):
        prefetched.append((list(video_ids), download))
        return list(video_ids)

    monkeypatch.setattr("shared.media.preview_cache.request_prefetch", fake_request_prefetch)

    best, ranked = catalog_routes.catalog_resolution.resolve_candidates(
        fake_api["get_downloader"], "Queen", "Bohemian Rhapsody", 354
    )

    assert best["id"] == "abcdefghijk"
    assert best["confidence"] > 0
    assert prefetched == [(["abcdefghijk"], False)]
    # The warm runs on the prefetch worker, so the request thread never blocks
    # on a second yt-dlp extraction.
    fake_dl.downloader.get_resolved_stream.assert_not_called()


def test_resolve_candidates_reuses_a_legacy_video_without_provider_search(monkeypatch, tmp_path):
    catalog_routes.catalog_resolution._resolutions.clear()
    fake_db = MagicMock()
    cached_row = {
        "id": "cachedvideo_01",
        "title": "Cached Track",
        "duration": 200,
        "thumbnail": "https://example.test/x.jpg",
        "webpage_url": "https://www.youtube.com/watch?v=cachedvideo_01",
        "channel": "Artist",
        "confidence": 0.9,
        "confidence_reason": "title",
        "candidates": [],
    }
    fake_db.get_cached_resolution.return_value = cached_row
    monkeypatch.setattr(catalog_routes.catalog_resolution, "instance_db", lambda: fake_db)

    fake_api = _fake_api(LibraryMetadata(version=1, tracks=[], playlists={}, settings={}))
    monkeypatch.setattr(catalog_search, "engine_api", lambda: fake_api)

    best, ranked = catalog_routes.catalog_resolution.resolve_candidates(
        fake_api["get_downloader"], "Artist", "Cached Track", 200
    )

    assert best["id"] == "cachedvideo_01"
    fake_api["get_downloader"].return_value.downloader.search_match_candidates.assert_not_called()


# ── Artist & Album profile endpoint tests ──────────────────────────────────


def _track_full(track_id: str, title: str, artist: str, album: str = "Album") -> Track:
    return Track(
        id=track_id,
        title=title,
        artist=artist,
        album=album,
        duration=180,
        file_hash=f"hash-{track_id}",
        original_filename=f"{track_id}.mp3",
        file_size=1000,
        bitrate=320,
        format="mp3",
        youtube_id=f"yt{track_id}".ljust(11, "0")[:11],
    )


def _mock_deezer_artist_top(artist_id, limit=50, library_keys=None):
    return [
        catalog_search.catalog_item(
            item_id="deezer:track:101",
            item_type="track",
            source="deezer",
            title="Gecko",
            subtitle="Oliver Heldens",
            artist="Oliver Heldens",
            external_ids={"deezer_id": "101"},
            popularity=800000,
        ),
    ]


def _mock_deezer_artist_releases(artist_id, limit=100):
    return {
        "albums": [
            {"deezer_id": "201", "title": "Heldeep Sessions", "cover": "http://x/201.jpg", "year": 2020, "record_type": "album"},
        ],
        "singles_eps": [
            {"deezer_id": "202", "title": "Gecko", "cover": "http://x/202.jpg", "year": 2014, "record_type": "single"},
        ],
    }


def _mock_deezer_related(artist_id, limit=20):
    return [
        {"deezer_id": "301", "name": "Tchami", "picture": "http://x/301.jpg", "nb_fans": 500000},
    ]


def _mock_deezer_artist_profile(artist_id):
    return {"name": "Oliver Heldens", "picture": "http://x/oh.jpg", "nb_fans": 1200000}


def _mock_resolve_artist_id(name, deezer_id=None):
    if deezer_id:
        return deezer_id, []
    return "27", []


def _mock_resolve_artist_id_ambiguous(name, deezer_id=None):
    if deezer_id:
        return deezer_id, []
    return "27", [
        {"deezer_id": "99", "name": "Nirvana", "picture": "", "nb_fans": 100, "nb_album": 2},
    ]


def test_artist_endpoint_with_deezer_id(monkeypatch):
    metadata = LibraryMetadata(version=1, tracks=[], playlists={}, settings={})
    monkeypatch.setattr(catalog_search, "engine_api", lambda: _fake_api(metadata))
    monkeypatch.setattr(catalog_profiles.deezer_catalog, "resolve_artist_id", _mock_resolve_artist_id)
    monkeypatch.setattr(catalog_profiles, "_deezer_artist_profile", _mock_deezer_artist_profile)
    monkeypatch.setattr(catalog_profiles.deezer_catalog, "artist_top_tracks", _mock_deezer_artist_top)
    monkeypatch.setattr(catalog_profiles, "_deezer_artist_releases", _mock_deezer_artist_releases)
    monkeypatch.setattr(catalog_profiles.deezer_catalog, "related_artists", _mock_deezer_related)

    body = _make_app().test_client().get("/api/catalog/artist?name=Oliver+Heldens&deezer_id=27").get_json()

    assert body["resolved"] is True
    assert body["deezer_id"] == "27"
    assert body["metadata"]["name"] == "Oliver Heldens"
    assert body["metadata"]["nb_fans"] == 1200000
    assert len(body["top_tracks"]) == 1
    assert body["top_tracks"][0]["title"] == "Gecko"
    assert len(body["albums"]) == 1
    assert len(body["related_artists"]) == 1
    assert body["related_artists"][0]["name"] == "Tchami"
    assert body["in_library"] is False
    assert body["cached"] is False


def test_artist_endpoint_by_name_only(monkeypatch):
    metadata = LibraryMetadata(version=1, tracks=[], playlists={}, settings={})
    monkeypatch.setattr(catalog_search, "engine_api", lambda: _fake_api(metadata))
    monkeypatch.setattr(catalog_profiles.deezer_catalog, "resolve_artist_id", _mock_resolve_artist_id)
    monkeypatch.setattr(catalog_profiles, "_deezer_artist_profile", _mock_deezer_artist_profile)
    monkeypatch.setattr(catalog_profiles.deezer_catalog, "artist_top_tracks", _mock_deezer_artist_top)
    monkeypatch.setattr(catalog_profiles, "_deezer_artist_releases", _mock_deezer_artist_releases)
    monkeypatch.setattr(catalog_profiles.deezer_catalog, "related_artists", _mock_deezer_related)

    body = _make_app().test_client().get("/api/catalog/artist?name=Oliver+Heldens").get_json()

    assert body["resolved"] is True
    assert body["deezer_id"] == "27"
    assert body["candidates"] == []


def test_artist_endpoint_ambiguous_name(monkeypatch):
    metadata = LibraryMetadata(version=1, tracks=[], playlists={}, settings={})
    monkeypatch.setattr(catalog_search, "engine_api", lambda: _fake_api(metadata))
    monkeypatch.setattr(catalog_profiles.deezer_catalog, "resolve_artist_id", _mock_resolve_artist_id_ambiguous)
    monkeypatch.setattr(catalog_profiles, "_deezer_artist_profile", _mock_deezer_artist_profile)
    monkeypatch.setattr(catalog_profiles.deezer_catalog, "artist_top_tracks", _mock_deezer_artist_top)
    monkeypatch.setattr(catalog_profiles, "_deezer_artist_releases", _mock_deezer_artist_releases)
    monkeypatch.setattr(catalog_profiles.deezer_catalog, "related_artists", _mock_deezer_related)

    body = _make_app().test_client().get("/api/catalog/artist?name=Nirvana").get_json()

    assert body["resolved"] is True
    assert body["deezer_id"] == "27"
    assert len(body["candidates"]) == 1
    assert body["candidates"][0]["deezer_id"] == "99"


def test_artist_endpoint_not_in_deezer(monkeypatch):
    metadata = LibraryMetadata(version=1, tracks=[_track_full("local-1", "Local Song", "Obscure Artist")], playlists={}, settings={})
    monkeypatch.setattr(catalog_search, "engine_api", lambda: _fake_api(metadata))
    monkeypatch.setattr(catalog_profiles.deezer_catalog, "resolve_artist_id", lambda name, deezer_id=None: (None, []))
    monkeypatch.setattr(catalog_profiles, "_deezer_artist_profile", _mock_deezer_artist_profile)
    monkeypatch.setattr(catalog_profiles.deezer_catalog, "artist_top_tracks", _mock_deezer_artist_top)

    body = _make_app().test_client().get("/api/catalog/artist?name=Obscure+Artist").get_json()

    assert body["resolved"] is False
    assert body["deezer_id"] is None
    assert body["top_tracks"] == []
    assert body["albums"] == []
    assert body["singles_eps"] == []
    assert body["in_library"] is True


def test_artist_endpoint_caching(monkeypatch):
    metadata = LibraryMetadata(version=1, tracks=[], playlists={}, settings={})
    monkeypatch.setattr(catalog_search, "engine_api", lambda: _fake_api(metadata))
    monkeypatch.setattr(catalog_profiles.deezer_catalog, "resolve_artist_id", _mock_resolve_artist_id)
    monkeypatch.setattr(catalog_profiles, "_deezer_artist_profile", _mock_deezer_artist_profile)
    monkeypatch.setattr(catalog_profiles.deezer_catalog, "artist_top_tracks", _mock_deezer_artist_top)
    monkeypatch.setattr(catalog_profiles, "_deezer_artist_releases", _mock_deezer_artist_releases)
    monkeypatch.setattr(catalog_profiles.deezer_catalog, "related_artists", _mock_deezer_related)

    client = _make_app().test_client()
    body1 = client.get("/api/catalog/artist?name=Oliver+Heldens").get_json()
    body2 = client.get("/api/catalog/artist?name=Oliver+Heldens").get_json()

    assert body1["cached"] is False
    assert body2["cached"] is True


def test_artist_endpoint_in_library_badge(monkeypatch):
    metadata = LibraryMetadata(version=1, tracks=[_track_full("local-1", "Gecko", "Oliver Heldens")], playlists={}, settings={})
    monkeypatch.setattr(catalog_search, "engine_api", lambda: _fake_api(metadata))
    monkeypatch.setattr(catalog_profiles.deezer_catalog, "resolve_artist_id", _mock_resolve_artist_id)
    monkeypatch.setattr(catalog_profiles, "_deezer_artist_profile", _mock_deezer_artist_profile)

    def top_with_library(artist_id, limit=50, library_keys=None):
        item = catalog_search.catalog_item(
            item_id="deezer:track:101",
            item_type="track",
            source="deezer",
            title="Gecko",
            subtitle="Oliver Heldens",
            artist="Oliver Heldens",
            external_ids={"deezer_id": "101"},
            in_library=("oliver heldens\x00gecko" in (library_keys or set())),
        )
        return [item]

    monkeypatch.setattr(catalog_profiles.deezer_catalog, "artist_top_tracks", top_with_library)
    monkeypatch.setattr(catalog_profiles, "_deezer_artist_releases", _mock_deezer_artist_releases)
    monkeypatch.setattr(catalog_profiles.deezer_catalog, "related_artists", _mock_deezer_related)

    body = _make_app().test_client().get("/api/catalog/artist?name=Oliver+Heldens").get_json()

    assert body["in_library"] is True
    assert body["top_tracks"][0]["title"] == "Gecko"
    assert body["top_tracks"][0]["action_state"]["in_library"] is True


def test_album_endpoint_with_deezer_id(monkeypatch):
    metadata = LibraryMetadata(version=1, tracks=[], playlists={}, settings={})
    monkeypatch.setattr(catalog_search, "engine_api", lambda: _fake_api(metadata))

    def mock_album_profile(album_id, library_keys=None):
        return {
            "title": "Heldeep Sessions",
            "artist": "Oliver Heldens",
            "cover": "http://x/201.jpg",
            "year": 2020,
            "genre": "Electronic",
            "tracklist": [
                catalog_search.catalog_item(
                    item_id="deezer:track:201",
                    item_type="track",
                    source="deezer",
                    title="Track One",
                    subtitle="Oliver Heldens",
                    artist="Oliver Heldens",
                    external_ids={"deezer_id": "201"},
                ),
            ],
        }

    monkeypatch.setattr(catalog_profiles, "_deezer_album_profile", mock_album_profile)

    body = _make_app().test_client().get("/api/catalog/album?name=Heldeep+Sessions&deezer_id=201&artist=Oliver+Heldens").get_json()

    assert body["resolved"] is True
    assert body["title"] == "Heldeep Sessions"
    assert body["artist"] == "Oliver Heldens"
    assert body["year"] == 2020
    assert body["genre"] == "Electronic"
    assert len(body["tracklist"]) == 1
    assert body["tracklist"][0]["title"] == "Track One"


def test_album_ownership_does_not_transfer_to_a_different_recording_with_the_same_tags(monkeypatch):
    artist = {"id": 27, "name": "Oliver Heldens"}
    local = _track_full("local-1", "Song", artist["name"], "Album")
    metadata = LibraryMetadata(version=1, tracks=[replace(local, isrc="USAAA0000001")], playlists={}, settings={})
    tracks = [
        {"id": track_id, "title": "Song", "artist": artist, "duration": 180, "isrc": isrc, "track_position": index}
        for index, (track_id, isrc) in enumerate([(100, "USAAA0000001"), (101, "USAAA0000002")], 1)
    ]
    monkeypatch.setattr(catalog_search, "engine_api", lambda: _fake_api(metadata))
    monkeypatch.setattr(catalog_profiles.deezer, "album", lambda _: {
        "id": 201, "title": "Album", "artist": artist, "tracks": {"data": tracks},
    })
    monkeypatch.setattr(catalog_profiles, "_deezer_album_tracks", lambda album_id, embedded: embedded)
    monkeypatch.setattr(catalog_profiles, "_deezer_artist_releases", _mock_deezer_artist_releases)

    response = _make_app().test_client().get("/api/catalog/album?name=Album&deezer_id=201&artist=Oliver+Heldens")

    owned, other = response.get_json()["tracklist"]
    assert owned["track_id"] == local.id
    assert owned["action_state"]["in_library"] is True
    assert other["track_id"] is None
    assert other["action_state"]["in_library"] is False
    assert owned["recording_ambiguous"] is other["recording_ambiguous"] is True
    assert other["raw"]["deezer_album_id"] == "201"
    assert other["raw"]["track_number"] == 2


def test_album_endpoint_by_name(monkeypatch):
    metadata = LibraryMetadata(version=1, tracks=[], playlists={}, settings={})
    monkeypatch.setattr(catalog_search, "engine_api", lambda: _fake_api(metadata))
    monkeypatch.setattr(catalog_profiles, "_resolve_album_deezer_id", lambda name, artist, artist_id="": "201")

    def mock_album_profile(album_id, library_keys=None):
        return {
            "title": "Heldeep Sessions",
            "artist": "Oliver Heldens",
            "cover": "http://x/201.jpg",
            "year": 2020,
            "genre": "",
            "tracklist": [],
        }

    monkeypatch.setattr(catalog_profiles, "_deezer_album_profile", mock_album_profile)

    body = _make_app().test_client().get("/api/catalog/album?name=Heldeep+Sessions&artist=Oliver+Heldens").get_json()

    assert body["resolved"] is True
    assert body["title"] == "Heldeep Sessions"


def test_album_endpoint_not_in_deezer(monkeypatch):
    metadata = LibraryMetadata(version=1, tracks=[_track_full("local-1", "Local Track", "Oliver Heldens", "Local Album")], playlists={}, settings={})
    monkeypatch.setattr(catalog_search, "engine_api", lambda: _fake_api(metadata))
    monkeypatch.setattr(catalog_profiles, "_resolve_album_deezer_id", lambda name, artist, artist_id="": None)

    body = _make_app().test_client().get("/api/catalog/album?name=Local+Album&artist=Oliver+Heldens").get_json()

    assert body["resolved"] is False
    assert body["in_library"] is True
    assert body["tracklist"] == []


# ──────────────────────────────────────────────────────────────────────────
# Regressions: Deezer release partitioning, greenlet failures, cache bounds
# ──────────────────────────────────────────────────────────────────────────


def _deezer_album_row(album_id: str, title: str, record_type: str, release_date: str = "2020-01-01"):
    """A row shaped like a real artist/<id>/albums entry.

    Deliberately has no `nb_tracks` key, because the live endpoint does not
    return one — that absence is what made the old `track_count` always 0.
    """
    return {
        "id": album_id,
        "title": title,
        "record_type": record_type,
        "release_date": release_date,
        "cover_xl": f"http://x/{album_id}.jpg",
        "explicit_lyrics": False,
    }


def test_artist_releases_partition_by_record_type(monkeypatch):
    """Deezer ignores the `type` argument on artist/<id>/albums: every value
    returns the same mixed rows. Partitioning must come from record_type, and
    the fetch must happen exactly once rather than per rail."""
    calls = []

    def fake_get(path, params=None, timeout=8):
        calls.append((path, dict(params or {})))
        return {
            "data": [
                _deezer_album_row("1", "Real Album", "album"),
                _deezer_album_row("2", "A Single", "single"),
                _deezer_album_row("3", "An EP", "ep"),
                _deezer_album_row("4", "Another Album", "album"),
            ]
        }

    monkeypatch.setattr(catalog_profiles.deezer, "get", fake_get)

    out = catalog_profiles._deezer_artist_releases("27")

    assert [a["title"] for a in out["albums"]] == ["Real Album", "Another Album"]
    assert [s["title"] for s in out["singles_eps"]] == ["A Single", "An EP"]
    assert len(calls) == 1, "releases must be fetched once, not once per rail"
    assert "type" not in calls[0][1], "Deezer ignores `type`; sending it implies a filter that does not exist"


def test_artist_releases_treats_unknown_record_type_as_album(monkeypatch):
    monkeypatch.setattr(
        catalog_profiles.deezer,
        "get",
        lambda path, params=None, timeout=8: {"data": [_deezer_album_row("9", "Odd One", "compilation")]},
    )

    out = catalog_profiles._deezer_artist_releases("27")

    assert [a["title"] for a in out["albums"]] == ["Odd One"]
    assert out["singles_eps"] == []


def test_artist_releases_omit_track_count(monkeypatch):
    """artist/<id>/albums carries no nb_tracks, so no track_count is emitted
    rather than a hardcoded 0 that the UI would render as a blank count."""
    monkeypatch.setattr(
        catalog_profiles.deezer,
        "get",
        lambda path, params=None, timeout=8: {"data": [_deezer_album_row("1", "Real Album", "album")]},
    )

    album = catalog_profiles._deezer_artist_releases("27")["albums"][0]

    assert "track_count" not in album
    assert album["year"] == 2020
    assert album["release_date"] == "2020-01-01"
    assert album["record_type"] == "album"


def test_artist_endpoint_returns_latest_release(monkeypatch):
    metadata = LibraryMetadata(version=1, tracks=[], playlists={}, settings={})
    monkeypatch.setattr(catalog_search, "engine_api", lambda: _fake_api(metadata))
    monkeypatch.setattr(catalog_profiles.deezer_catalog, "resolve_artist_id", _mock_resolve_artist_id)
    monkeypatch.setattr(catalog_profiles, "_deezer_artist_profile", _mock_deezer_artist_profile)
    monkeypatch.setattr(catalog_profiles.deezer_catalog, "artist_top_tracks", _mock_deezer_artist_top)
    monkeypatch.setattr(catalog_profiles.deezer_catalog, "related_artists", _mock_deezer_related)
    monkeypatch.setattr(
        catalog_profiles,
        "_deezer_artist_releases",
        lambda artist_id, limit=100: {
            "albums": [
                {"deezer_id": "201", "title": "Older Album", "cover": "http://x/201.jpg", "year": 2020, "release_date": "2020-05-01", "record_type": "album"},
            ],
            "singles_eps": [
                {"deezer_id": "202", "title": "Newest Single", "cover": "http://x/202.jpg", "year": 2024, "release_date": "2024-11-15", "record_type": "single"},
            ],
        },
    )

    body = _make_app().test_client().get("/api/catalog/artist?name=Oliver+Heldens&deezer_id=27").get_json()

    assert body["latest_release"]["deezer_id"] == "202"
    assert body["latest_release"]["title"] == "Newest Single"
    assert body["latest_release"]["release_date"] == "2024-11-15"
    assert body["latest_release"]["record_type"] == "single"


def test_iso_release_date_rejects_invalid_calendar_dates(monkeypatch):
    assert catalog_profiles._iso_release_date("2024-00-00") == ""
    assert catalog_profiles._iso_release_date("2024-99-99") == ""
    assert catalog_profiles._iso_release_date("2024-02-30") == ""
    assert catalog_profiles._iso_release_date("2024-02-29") == "2024-02-29"

    monkeypatch.setattr(
        catalog_profiles.deezer,
        "get",
        lambda path, params=None, timeout=8: {
            "data": [
                _deezer_album_row("1", "Bogus Date", "album", "2024-99-99"),
                _deezer_album_row("2", "Zero Month", "album", "2024-00-00"),
                _deezer_album_row("3", "Real Release", "album", "2024-05-10"),
            ]
        },
    )
    out = catalog_profiles._deezer_artist_releases("27")
    by_id = {a["deezer_id"]: a for a in out["albums"]}
    assert by_id["1"]["release_date"] == ""
    assert by_id["2"]["release_date"] == ""
    assert by_id["3"]["release_date"] == "2024-05-10"
    assert max(out["albums"], key=catalog_profiles._release_sort_key)["deezer_id"] == "3"


def test_album_profile_exposes_metadata_and_duration_fallback(monkeypatch):
    def fake_get(path, params=None, timeout=8):
        if path == "album/555":
            return {
                "id": 555,
                "title": "Homework",
                "artist": {"id": 27, "name": "Daft Punk"},
                "cover_xl": "http://x/555.jpg",
                "release_date": "1997-01-20",
                "label": "Virgin Records",
                "duration": 0,
                "record_type": "album",
                "genres": {"data": [{"name": "Electronic"}, {"name": "House"}]},
                "tracks": {"data": []},
            }
        if path == "album/555/tracks":
            return {
                "total": 2,
                "data": [
                    {"id": 1, "title": "Daftendirekt", "duration": 164, "artist": {"name": "Daft Punk"}, "track_position": 1, "disk_number": 1},
                    {"id": 2, "title": "WDPK 83.7 FM", "duration": 28, "artist": {"name": "Daft Punk"}, "track_position": 2, "disk_number": 1},
                ],
            }
        raise AssertionError(path)

    monkeypatch.setattr(catalog_profiles.deezer, "get", fake_get)

    profile = catalog_profiles._deezer_album_profile("555")

    assert profile["release_date"] == "1997-01-20"
    assert profile["label"] == "Virgin Records"
    assert profile["duration"] == 192
    assert profile["record_type"] == "album"
    assert profile["artist_deezer_id"] == "27"
    assert profile["genre"] == "Electronic, House"


def test_album_profile_credits_all_main_contributors_and_omits_more_by_artist(monkeypatch):
    metadata = LibraryMetadata(version=1, tracks=[], playlists={}, settings={})
    monkeypatch.setattr(catalog_search, "engine_api", lambda: _fake_api(metadata))
    calls: list[str] = []

    def fake_get(path, params=None, timeout=8):
        calls.append(path)
        if path == "album/1126150202":
            return {
                "id": 1126150202,
                "title": "Midnight Jazz Confidential",
                "record_type": "album",
                "release_date": "2026-11-20",
                "label": "CAM Sugar",
                "duration": 3600,
                "artist": {"id": 2738, "name": "Piero Piccioni"},
                "contributors": [
                    {"id": 2738, "name": "Piero Piccioni", "role": "Main", "type": "artist"},
                    {"id": 1536, "name": "Ennio Morricone", "role": "Main", "type": "artist"},
                    {"id": 1536, "name": "Ennio Morricone", "role": "Main", "type": "artist"},
                    {"id": 5741, "name": "Nino Rota", "role": "Main", "type": "artist"},
                    {"id": 134189, "name": "Philippe Sarde", "role": "Main", "type": "artist"},
                    {"id": 9999, "name": "Guest Soloist", "role": "Featured", "type": "artist"},
                ],
                "tracks": {"data": []},
            }
        if path == "album/1126150202/tracks":
            return {
                "total": 1,
                "data": [
                    {"id": 1, "title": "A notte fonda", "duration": 197, "artist": {"name": "Riz Ortolani"}, "track_position": 1, "disk_number": 1},
                ],
            }
        raise AssertionError(path)

    monkeypatch.setattr(catalog_profiles.deezer, "get", fake_get)

    body = _make_app().test_client().get(
        "/api/catalog/album?name=Midnight+Jazz+Confidential&artist=Ennio+Morricone&deezer_id=1126150202"
    ).get_json()

    assert body["resolved"] is True
    assert body["artist"] == "Piero Piccioni, Ennio Morricone, Nino Rota, Philippe Sarde"
    assert body["artists"] == ["Piero Piccioni", "Ennio Morricone", "Nino Rota", "Philippe Sarde"]
    assert body["artist_deezer_id"] is None
    assert body["more_by_artist"] == []
    assert not any(path.endswith("/albums") for path in calls)


def test_album_profile_omits_artist_deezer_id_for_various_artists_5080(monkeypatch):
    metadata = LibraryMetadata(version=1, tracks=[], playlists={}, settings={})
    monkeypatch.setattr(catalog_search, "engine_api", lambda: _fake_api(metadata))
    calls: list[str] = []

    def fake_get(path, params=None, timeout=8):
        calls.append(path)
        if path == "album/777":
            return {
                "id": 777,
                "title": "Cinema Sampler",
                "record_type": "compile",
                "release_date": "2026-10-01",
                "artist": {"id": 5080, "name": "Various Artists"},
                "contributors": [
                    {"id": 5080, "name": "Various Artists", "role": "Main", "type": "artist"},
                ],
                "tracks": {"data": []},
            }
        if path == "album/777/tracks":
            return {"total": 0, "data": []}
        raise AssertionError(path)

    monkeypatch.setattr(catalog_profiles.deezer, "get", fake_get)

    body = _make_app().test_client().get("/api/catalog/album?name=Cinema+Sampler&deezer_id=777").get_json()

    assert body["resolved"] is True
    assert body["artist"] == "Various Artists"
    assert body["artist_deezer_id"] is None
    assert body["more_by_artist"] == []
    assert not any(path.endswith("/albums") for path in calls)


def test_album_endpoint_more_by_artist_excludes_self_caps_12_and_sorts_newest(monkeypatch):
    metadata = LibraryMetadata(version=1, tracks=[], playlists={}, settings={})
    monkeypatch.setattr(catalog_search, "engine_api", lambda: _fake_api(metadata))
    monkeypatch.setattr(
        catalog_profiles,
        "_deezer_album_profile",
        lambda album_id, library_keys=None: {
            "title": "Current Album",
            "artist": "Daft Punk",
            "artist_deezer_id": "27",
            "cover": "http://x/200.jpg",
            "year": 2020,
            "release_date": "2020-06-01",
            "label": "Daft Life",
            "duration": 3120,
            "record_type": "album",
            "genre": "Electronic",
            "tracklist": [],
        },
    )
    albums = [
        {"deezer_id": "200", "title": "Current Album", "cover": "", "year": 2020, "release_date": "2020-06-01", "record_type": "album"},
        *[
            {"deezer_id": str(300 + i), "title": f"Album {i}", "cover": "", "year": 2000 + i, "release_date": f"{2000 + i}-01-01", "record_type": "album"}
            for i in range(10)
        ],
    ]
    singles = [
        {"deezer_id": str(400 + i), "title": f"Single {i}", "cover": "", "year": 2021 + i, "release_date": f"{2021 + i}-03-10", "record_type": "single"}
        for i in range(5)
    ]
    monkeypatch.setattr(
        catalog_profiles,
        "_deezer_artist_releases",
        lambda artist_id, limit=100: {"albums": albums, "singles_eps": singles},
    )

    body = _make_app().test_client().get("/api/catalog/album?name=Current+Album&deezer_id=200&artist=Daft+Punk").get_json()

    assert body["release_date"] == "2020-06-01"
    assert body["label"] == "Daft Life"
    assert body["duration"] == 3120
    assert body["record_type"] == "album"
    assert body["artist_deezer_id"] == "27"
    more = body["more_by_artist"]
    assert len(more) == 12
    assert all(entry["deezer_id"] != "200" for entry in more)
    dates = [entry["release_date"] for entry in more]
    assert dates == sorted(dates, reverse=True)
    assert more[0]["deezer_id"] == "404"


def test_album_endpoint_more_by_artist_failure_is_partial(monkeypatch):
    metadata = LibraryMetadata(version=1, tracks=[], playlists={}, settings={})
    monkeypatch.setattr(catalog_search, "engine_api", lambda: _fake_api(metadata))
    monkeypatch.setattr(
        catalog_profiles,
        "_deezer_album_profile",
        lambda album_id, library_keys=None: {
            "title": "Current Album",
            "artist": "Daft Punk",
            "artist_deezer_id": "27",
            "cover": "",
            "year": 2020,
            "release_date": "2020-06-01",
            "label": "Daft Life",
            "duration": 2400,
            "record_type": "album",
            "genre": "Electronic",
            "tracklist": [],
        },
    )

    def boom(artist_id, limit=100):
        raise RuntimeError("deezer 503")

    monkeypatch.setattr(catalog_profiles, "_deezer_artist_releases", boom)

    body = _make_app().test_client().get("/api/catalog/album?name=Current+Album&deezer_id=201&artist=Daft+Punk").get_json()

    assert body["resolved"] is True
    assert body["more_by_artist"] == []
    assert {"source": "deezer", "error": "deezer 503"} in body["partial_failures"]


def test_artist_endpoint_reports_failing_fetch_instead_of_null(monkeypatch):
    """A fetch that raises must surface in partial_failures and leave the rail
    an empty list. Reading greenlet .value swallowed the error and emitted null."""
    metadata = LibraryMetadata(version=1, tracks=[], playlists={}, settings={})
    monkeypatch.setattr(catalog_search, "engine_api", lambda: _fake_api(metadata))
    monkeypatch.setattr(catalog_profiles.deezer_catalog, "resolve_artist_id", _mock_resolve_artist_id)
    monkeypatch.setattr(catalog_profiles, "_deezer_artist_profile", _mock_deezer_artist_profile)
    monkeypatch.setattr(catalog_profiles.deezer_catalog, "artist_top_tracks", _mock_deezer_artist_top)
    monkeypatch.setattr(catalog_profiles.deezer_catalog, "related_artists", _mock_deezer_related)

    def boom(artist_id, limit=100):
        raise RuntimeError("deezer 503")

    monkeypatch.setattr(catalog_profiles, "_deezer_artist_releases", boom)

    body = _make_app().test_client().get("/api/catalog/artist?name=Oliver+Heldens").get_json()

    assert body["albums"] == []
    assert body["singles_eps"] == []
    assert body["albums"] is not None and body["singles_eps"] is not None
    assert {"source": "deezer", "error": "deezer 503"} in body["partial_failures"]
    # An unrelated rail still resolves.
    assert body["top_tracks"][0]["title"] == "Gecko"


def test_gather_reports_timed_out_job(monkeypatch):
    """A greenlet still running at the deadline leaves both .value and
    .exception unset, so it must be reported from .successful()."""
    pytest.importorskip("gevent")
    import gevent

    monkeypatch.setattr(catalog_search, "DEEZER_FANOUT_TIMEOUT_SEC", 0.05)
    failures = []

    def slow():
        gevent.sleep(5)
        return ["never"]

    results = catalog_profiles._gather((("slow", slow), ("fast", lambda: ["ok"])), failures)

    assert results.get("fast") == ["ok"]
    assert "slow" not in results
    assert failures == [{"source": "deezer", "error": "timed out"}]


def test_memo_resolve_caps_size_and_reports_hits():
    memo = Memo(ttl_sec=600, maxsize=3)
    for i in range(10):
        body, cached = catalog_search.memo_resolve(memo, f"k{i}", lambda i=i: {"v": i})
        assert cached is False

    assert len(memo) <= 3
    assert catalog_search.memo_resolve(memo, "k9", lambda: {"v": "recomputed"}) == ({"v": 9}, True)


def test_memo_resolve_drops_expired_entry():
    memo = Memo(ttl_sec=-1)
    catalog_search.memo_resolve(memo, "k", lambda: {"v": 1})
    assert memo.get(catalog_search._scoped("k")) is None


def test_cached_body_is_isolated_from_caller_mutation():
    memo = Memo(ttl_sec=600)
    first, _ = catalog_search.memo_resolve(memo, "k", lambda: {"v": 1})
    first["v"] = "mutated"
    assert catalog_search.memo_resolve(memo, "k", lambda: {"v": "recomputed"}) == ({"v": 1}, True)


def test_memo_resolve_collapses_concurrent_identical_searches():
    """One fan-out, not N. A cache only helps *after* the first call returns."""
    memo = Memo(ttl_sec=600)
    calls = []
    release = threading.Event()

    def compute():
        calls.append(1)
        release.wait(5)
        return {"v": "once"}

    results: list[dict] = []
    threads = [
        threading.Thread(target=lambda: results.append(catalog_search.memo_resolve(memo, "k", compute)[0]))
        for _ in range(5)
    ]
    for thread in threads:
        thread.start()
    time.sleep(0.05)
    release.set()
    for thread in threads:
        thread.join(5)

    assert len(calls) == 1
    assert results == [{"v": "once"}] * 5


def test_resolve_artist_id_returns_other_exact_matches_as_candidates(monkeypatch):
    monkeypatch.setattr(
        catalog_profiles.deezer_catalog,
        "_artist_search",
        lambda name, limit=10: [
            {"deezer_id": "1", "name": "Nirvana", "picture": "", "nb_fans": 10, "nb_album": 1},
            {"deezer_id": "2", "name": "Nirvana", "picture": "", "nb_fans": 900, "nb_album": 2},
            {"deezer_id": "3", "name": "Nirvana UK", "picture": "", "nb_fans": 5, "nb_album": 1},
        ],
    )

    resolved, candidates = catalog_profiles.deezer_catalog.resolve_artist_id("Nirvana")

    assert resolved == "2", "most-followed exact match wins"
    assert [c["deezer_id"] for c in candidates] == ["1"]


def test_resolve_artist_id_matches_across_diacritics(monkeypatch):
    # Deezer's real search for a tag written without the umlaut.
    monkeypatch.setattr(
        catalog_profiles.deezer_catalog,
        "_artist_search",
        lambda name, limit=10: [
            {"deezer_id": "692", "name": "Blue Öyster Cult", "picture": "https://x/b.jpg", "nb_fans": 143273, "nb_album": 50},
            {"deezer_id": "412304431", "name": "Blue Oyster Cult", "picture": "", "nb_fans": 0, "nb_album": 1},
            {"deezer_id": "462297", "name": "Karaoke - Blue Öyster Cult", "picture": "", "nb_fans": 13, "nb_album": 1},
        ],
    )

    resolved, candidates = catalog_profiles.deezer_catalog.resolve_artist_id("Blue Oyster Cult")

    assert resolved == "692", "the band, not its empty namesake"
    assert [c["deezer_id"] for c in candidates] == ["412304431"]


def test_select_artist_matches_separates_homonyms_from_diacritic_variants():
    select = catalog_profiles.deezer_catalog.select_artist_matches

    # 1. Undecorated query with real literal matches: HALŌ must never beat Halo.
    halo_rows = [
        {"id": 89290162, "name": "Halo", "nb_fan": 2},
        {"id": 139303402, "name": "Halo", "nb_fan": 24},
        {"id": 422708332, "name": "HALŌ", "nb_fan": 39},
        {"id": 217605285, "name": "Halo", "nb_fan": 2170},
    ]
    assert [r["id"] for r in select("Halo", halo_rows)] == [217605285, 139303402, 89290162, 422708332]

    # Even in a degraded window without the 2170-fan OST, real literal "Halo" (24 fans)
    # still leads over folded "HALŌ" (39 fans; ratio < 100x and < 1000 fans).
    degraded_halo_rows = [
        {"id": 139303402, "name": "Halo", "nb_fan": 24},
        {"id": 422708332, "name": "HALŌ", "nb_fan": 39},
    ]
    assert select("Halo", degraded_halo_rows)[0]["id"] == 139303402

    # 2. Query with explicit diacritics: HALŌ leads and Halo cannot crush it.
    assert select("HALŌ", halo_rows)[0]["id"] == 422708332

    # 3. NFC vs NFD equivalence for explicit diacritics.
    assert select("HALO\u0304", [{"id": 422708332, "name": "HAL\u014c", "nb_fan": 39}, {"id": 217605285, "name": "Halo", "nb_fan": 2170}])[0]["id"] == 422708332

    # 4. Undecorated queries for canonical artists with diacritics still win.
    assert select("Jose Gonzalez", [{"id": 1, "name": "Jose Gonzalez", "nb_fan": 1}, {"id": 1169, "name": "José González", "nb_fan": 121665}])[0]["id"] == 1169
    assert select("Rosalia", [{"id": 637, "name": "Rosalia", "nb_fan": 34}, {"id": 554792, "name": "ROSALÍA", "nb_fan": 1072880}])[0]["id"] == 554792
    assert select("Zoe", [{"id": 528, "name": "Zoe", "nb_fan": 562}, {"id": 58585, "name": "Zoé", "nb_fan": 1130227}])[0]["id"] == 58585
    assert select("Motorhead", [{"id": 2996, "name": "Motörhead", "nb_fan": 1123385}])[0]["id"] == 2996
    # 0-fan literal stub loses to a 50+ fan accented indie artist.
    assert select("Indie", [{"id": 1, "name": "Indie", "nb_fan": 0}, {"id": 2, "name": "Ïndie", "nb_fan": 75}])[0]["id"] == 2

    # Hangul/Indic scripts (where NFD decomposes without combining marks) must not bypass folded_dominates.
    hangul_rows = [
        {"id": 10, "name": "아이유 Cafe", "nb_fan": 0},
        {"id": 20, "name": "아이유 Café", "nb_fan": 50000},
    ]
    assert select("아이유 Cafe", hangul_rows)[0]["id"] == 20

    # When folded_dominates is True, literal artists outrank tiny accented stubs in candidate alternates.
    zoe_rows = [
        {"id": 58585, "name": "Zoé", "nb_fan": 1130227},
        {"id": 99999, "name": "Zöe", "nb_fan": 2},
        {"id": 5285063, "name": "Zoe", "nb_fan": 562},
    ]
    assert [r["id"] for r in select("Zoe", zoe_rows)] == [58585, 5285063, 99999]

    # Duplicate artist IDs are deduplicated and bool/negative/non-numeric fan counts are safe.
    noisy_rows = [
        {"id": 1, "name": "Halo", "nb_fan": True},
        {"id": 2, "name": "Halo", "nb_fan": -50},
        {"id": 3, "name": "Halo", "nb_fan": "not-a-number"},
        {"id": 4, "name": "Halo", "nb_fan": 100},
        {"id": 4, "name": "Halo", "nb_fan": 100},
        {"id": 5, "name": "HALŌ", "nb_fan": 900},
    ]
    assert [r["id"] for r in select("Halo", noisy_rows)] == [4, 1, 2, 3, 5]


def test_resolve_artist_id_uses_limit_25_and_caps_candidates_to_8(monkeypatch):
    asked = []

    def fake_search(name):
        asked.append(name)
        return [
            {"deezer_id": str(i), "name": "Halo", "picture": "", "nb_fans": 100 - i, "nb_album": 1}
            for i in range(15)
        ]

    monkeypatch.setattr(catalog_profiles.deezer_catalog, "_artist_search", fake_search)
    resolved, candidates = catalog_profiles.deezer_catalog.resolve_artist_id("Halo")

    assert asked == ["Halo"]
    assert resolved == "0"
    assert len(candidates) == 8
    assert [c["deezer_id"] for c in candidates] == [str(i) for i in range(1, 9)]


def test_resolve_artist_id_does_not_assign_a_profile_from_a_fuzzy_name(monkeypatch):
    fuzzy_rows = [
        {"deezer_id": "top-fuzzy", "name": "Daft Punk feat. Friends", "picture": "", "nb_fans": 500, "nb_album": 1},
        *[
            {"deezer_id": f"mid-{i}", "name": f"Daft Cover {i}", "picture": "", "nb_fans": 10, "nb_album": 1}
            for i in range(9)
        ],
        {"deezer_id": "tail-mega", "name": "Unrelated Mega Star", "picture": "", "nb_fans": 9999999, "nb_album": 50},
    ]
    monkeypatch.setattr(catalog_profiles.deezer_catalog, "_artist_search", lambda name, limit=10: fuzzy_rows)

    resolved, candidates = catalog_profiles.deezer_catalog.resolve_artist_id("Daft Punk")

    assert resolved is None
    assert candidates[0]["deezer_id"] == "top-fuzzy"
    assert all(c["deezer_id"] != "tail-mega" for c in candidates)


def test_resolve_album_id_matches_across_diacritics(monkeypatch):
    rows = [
        {"id": 1, "title": "Something Else", "artist": {"name": "Víctor Manuel"}},
        {"id": 2, "title": "Agents of Fortune", "artist": {"name": "Blue Öyster Cult"}},
        {"id": 3, "title": "Sólo pienso en ti", "artist": {"name": "Victor Manuel"}},
    ]
    asked = []
    monkeypatch.setattr(catalog_profiles.deezer, "get", lambda path, params=None, timeout=8: asked.append((path, params)) or {"data": rows})

    assert catalog_profiles._resolve_album_deezer_id("Solo pienso en ti", "Víctor Manuel") == "3"
    # A plain album search: the field syntax finds nothing any more.
    assert asked == [("search/album", {"q": "Solo pienso en ti Víctor Manuel", "limit": 10})]


def test_resolve_album_id_prefers_the_artists_own_album(monkeypatch):
    rows = [
        {"id": 7, "title": "Loud", "artist": {"name": "Somebody Else"}},
        {"id": 8, "title": "Loud", "artist": {"name": "Rihanna"}},
    ]
    monkeypatch.setattr(catalog_profiles.deezer, "get", lambda path, params=None, timeout=8: {"data": rows})

    assert catalog_profiles._resolve_album_deezer_id("Loud", "Rihanna") == "8"
    assert catalog_profiles._resolve_album_deezer_id("Loud", "") is None


def test_resolve_album_id_takes_the_artists_edition_over_a_tribute(monkeypatch):
    rows = [
        {"id": 1, "title": "Abbey Road (Remastered 2009)", "artist": {"name": "The Beatles"}},
        {"id": 2, "title": "Abbey Road (2019 Mix)", "artist": {"name": "The Beatles"}},
        {"id": 3, "title": "Abbey Road", "artist": {"name": "The Beatles Complete On Ukulele"}},
    ]
    monkeypatch.setattr(catalog_profiles.deezer, "get", lambda path, params=None, timeout=8: {"data": rows})

    assert catalog_profiles._resolve_album_deezer_id("Abbey Road", "The Beatles") == "1"


# ── Owned-track key lookups ────────────────────────────────────────────────
#
# These used to walk the whole library per call, and a single /api/catalog/artist
# call made three of them. They are answered from one indexed pass now, so these
# tests check the index agrees with the scan it replaced.


def _naive_artist_keys(tracks, name):
    norm, key = fold_text, catalog_search._key
    name_key = norm(name)
    keys = set()
    for track in tracks:
        artist = track.artist or track.album_artist or ""
        if name_key and norm(artist) != name_key:
            continue
        keys.add(key(track.title or "", artist))
    return keys


def _naive_album_keys(tracks, album_name, artist):
    norm, key = fold_text, catalog_search._key
    album_key, artist_key = norm(album_name), norm(artist)
    keys = set()
    for track in tracks:
        t_artist = track.artist or track.album_artist or ""
        if album_key and norm(track.album or "") != album_key:
            continue
        if artist_key and norm(t_artist) != artist_key:
            continue
        keys.add(key(track.title or "", t_artist))
    return keys


@pytest.fixture()
def indexed_library(monkeypatch):
    tracks = [
        _track_full("t1", "Alpha", "Boards of Canada", album="Geogaddi"),
        _track_full("t2", "Beta", "Boards of Canada", album="Geogaddi"),
        _track_full("t3", "Gamma", "Boards of Canada", album="Tomorrow"),
        _track_full("t4", "Delta", "Aphex Twin", album="Geogaddi"),
        _track_full("t5", "Epsilon", "aphex twin", album="Drukqs"),
    ]
    monkeypatch.setattr(catalog_search, "_load_library_tracks", lambda: tracks)
    return tracks


@pytest.mark.parametrize(
    "artist",
    ["Boards of Canada", "boards of canada", "Aphex Twin", "Nobody", ""],
)
def test_artist_keys_match_a_full_scan(indexed_library, artist):
    from shared import request_scope

    with request_scope.request_scope():
        assert catalog_search.library_artist_keys(artist) == _naive_artist_keys(
            indexed_library, artist
        )


@pytest.mark.parametrize(
    ("album", "artist"),
    [
        ("Geogaddi", "Boards of Canada"),
        ("Geogaddi", ""),
        ("", "Aphex Twin"),
        ("", ""),
        ("Unknown", "Boards of Canada"),
    ],
)
def test_album_keys_match_a_full_scan(indexed_library, album, artist):
    from shared import request_scope

    with request_scope.request_scope():
        assert catalog_search.library_album_keys(album, artist) == _naive_album_keys(
            indexed_library, album, artist
        )


def test_songs_held_under_an_undecorated_name_are_owned_on_the_catalog_page(monkeypatch):
    from shared import request_scope

    tracks = [_track_full("t1", "(Don't Fear) The Reaper", "Blue Oyster Cult", album="Agents of Fortune")]
    monkeypatch.setattr(catalog_search, "_load_library_tracks", lambda: tracks)
    row = {
        "id": 3135556, "title": "(Don't Fear) The Reaper",
        "artist": {"id": 692, "name": "Blue Öyster Cult"},
        "album": {"id": 302127, "title": "Agents Of Fortune"},
    }

    with request_scope.request_scope():
        for page_name in ("Blue Öyster Cult", "Blue Oyster Cult"):
            keys = catalog_search.library_artist_keys(page_name)
            assert keys, page_name
            assert catalog_profiles.deezer_catalog.track_to_catalog_item(row, keys)["action_state"]["in_library"]
        assert catalog_search.library_album_keys("Agents Of Fortune", "Blue Öyster Cult")


def test_library_is_loaded_once_per_request(monkeypatch):
    from shared import request_scope

    calls = {"n": 0}

    def counting_load():
        calls["n"] += 1
        return []

    monkeypatch.setattr(catalog_search, "_load_library_tracks", counting_load)

    with request_scope.request_scope():
        catalog_search.library_artist_keys("A")
        catalog_search.library_album_keys("B", "C")
        catalog_search.library_tracks()

    assert calls["n"] == 1


@pytest.mark.parametrize("query", ["", "rosalia", "in rainbows", "rainbows in", "live", "nude", "closer nine", "a", "absent"])
def test_local_selection_matches_full_sort_reference(monkeypatch, query):
    import random
    import runpy
    from types import FunctionType

    frozen = runpy.run_path(str(_ROOT / "tests/fixtures/local_catalog_reference.py"))["_local_catalog"]
    reference = FunctionType(frozen.__code__, vars(catalog_search))
    rng = random.Random(47)
    tracks = [
        _track_full(
            f"t{rng.randrange(100):03}-{i}",
            rng.choice(["Nude", "In Rainbows", "Rosalía (Official Video)", "Live", "Closer", ""]),
            rng.choice(["Rosalía", "Rosalia", "Radiohead", "Nine Inch Nails", ""]),
            rng.choice(["In Rainbows", "Live", "Nude", "", "Álbum"]),
        ) for i in range(500)
    ]
    # Stable ties and fallback metadata must preserve the first representative.
    tracks[1].id = tracks[0].id
    tracks[1].title = tracks[0].title
    tracks[1].artist = tracks[0].artist
    tracks[1].album = tracks[0].album
    tracks[2].artist = ""
    tracks[2].album_artist = "Rosalía"
    monkeypatch.setattr(catalog_search, "library_tracks", lambda: tracks)
    assert catalog_search.local_catalog(query, 1) == reference(query, 1)
    tracks.reverse()
    assert catalog_search.local_catalog(query, 100) == reference(query, 100)


def test_local_scores_reuse_fields_without_retaining_previous_library(monkeypatch):
    tracks = [_track_full(str(i), f"Song {i}", "Rosalía", "Live") for i in range(500)]
    monkeypatch.setattr(catalog_search, "library_tracks", lambda: tracks)
    original = catalog_search.score_folded
    calls = []

    def counted(*args, **kwargs):
        calls.append(args[2])
        return original(*args, **kwargs)

    monkeypatch.setattr(catalog_search, "score_folded", counted)
    assert catalog_search.local_catalog("rosalia", 30)
    assert calls.count("rosalia") == 1
    assert calls.count("live") == 1
    for track in tracks:
        track.artist = "Changed"
    assert catalog_search.local_catalog("rosalia", 30) == []


def test_local_selection_handles_cache_eviction_and_concurrent_queries(monkeypatch):
    import runpy
    from concurrent.futures import ThreadPoolExecutor
    from types import FunctionType

    frozen = runpy.run_path(str(_ROOT / "tests/fixtures/local_catalog_reference.py"))["_local_catalog"]
    reference = FunctionType(frozen.__code__, vars(catalog_search))
    tracks = [_track_full(str(i), f"Song {i}", f"Artist {i}", f"Album {i}") for i in range(5000)]
    tracks.extend([_track_full("last", "Song 0", "Artist 0", "Album 0")])
    monkeypatch.setattr(catalog_search, "library_tracks", lambda: tracks)
    queries = ["artist", "album 0", "song", "absent"]
    expected = [reference(query, 30) for query in queries]
    with ThreadPoolExecutor(max_workers=4) as pool:
        actual = list(pool.map(lambda query: catalog_search.local_catalog(query, 30), queries))
    assert actual == expected


# ──────────────────────────────────────────────────────────────────────────
# Whole albums: every track, and the record a downloaded song belongs to
# ──────────────────────────────────────────────────────────────────────────


def _album_track_row(track_id: int, disc: int | None = None, position: int | None = None) -> dict:
    row = {
        "id": track_id,
        "title": f"Song {track_id}",
        "title_short": f"Song {track_id}",
        "duration": 200,
        "artist": {"id": 27, "name": "Daft Punk"},
    }
    if disc is not None:
        row["disk_number"] = disc
        row["track_position"] = position
    return row


def _long_album(monkeypatch, *, tracks_fail: bool = False):
    """A 47-track reissue: `album/<id>` embeds 25 of them and says nothing more;
    `album/<id>/tracks` pages through all of them, with disc and position."""
    listing = [_album_track_row(n, 1 if n <= 25 else 2, n if n <= 25 else n - 25) for n in range(1, 48)]
    calls = []

    def fake_get(path, params=None, timeout=8):
        calls.append((path, dict(params or {})))
        if path == "album/302127":
            embedded = [_album_track_row(n) for n in range(1, 26)]
            for row in embedded:
                row["album"] = {"id": 302127, "title": "Discovery", "cover_xl": "http://x/discovery.jpg"}
            return {
                "id": 302127, "title": "Discovery", "artist": {"id": 27, "name": "Daft Punk"},
                "cover_xl": "http://x/discovery.jpg", "release_date": "2001-03-07",
                "tracks": {"data": embedded},
            }
        if path == "album/302127/tracks":
            if tracks_fail:
                raise RuntimeError("deezer down")
            start = int(params["index"])
            return {"data": listing[start:start + min(20, int(params["limit"]))], "total": len(listing)}
        raise AssertionError(path)

    monkeypatch.setattr(catalog_profiles.deezer, "get", fake_get)
    return calls


def test_album_profile_lists_every_track_with_its_disc_and_position(monkeypatch):
    calls = _long_album(monkeypatch)

    profile = catalog_profiles._deezer_album_profile("302127")

    assert len(profile["tracklist"]) == 47
    last = profile["tracklist"][-1]
    assert last["raw"]["disc_number"] == 2
    assert last["raw"]["track_number"] == 22
    # The listing names each song's artist but not its record, which is this one.
    assert last["album"] == "Discovery"
    assert last["cover"] == "http://x/discovery.jpg"
    assert last["raw"]["deezer_album_id"] == "302127"
    # When the record came out and whose it is, which no track row names.
    assert last["raw"]["year"] == 2001
    assert last["raw"]["album_artist"] == "Daft Punk"
    assert [params["index"] for path, params in calls if path.endswith("/tracks")] == [0, 20, 40]


def test_album_profile_keeps_the_embedded_tracks_when_the_listing_fails(monkeypatch):
    _long_album(monkeypatch, tracks_fail=True)

    profile = catalog_profiles._deezer_album_profile("302127")

    assert len(profile["tracklist"]) == 25
    assert "track_number" not in profile["tracklist"][0]["raw"]
    # The embedded rows name their album without a date; the record supplies it.
    assert profile["tracklist"][0]["raw"]["year"] == 2001
    assert profile["tracklist"][0]["album"] == "Discovery"


def test_catalog_save_files_the_download_under_the_record_it_came_from(monkeypatch):
    metadata = LibraryMetadata(version=1, tracks=[], playlists={}, settings={})
    fake_api = _fake_api(metadata)
    monkeypatch.setattr(catalog_search, "engine_api", lambda: fake_api)

    response = _make_app().test_client().post(
        "/api/catalog/save",
        json={
            "artist": "Daft Punk",
            "title": "Digital Love",
            "confirm_video_id": "abcdefghijk",
            "album": "Discovery",
            "album_artist": "Daft Punk",
            "track_number": 3,
            "disc_number": 1,
            "year": 2001,
        },
    )

    assert response.status_code == 200
    evidence = fake_api["queue_manager_dl"].add.call_args.args[0]["metadata_evidence"]
    assert evidence["album"] == "Discovery"
    assert evidence["album_artist"] == "Daft Punk"
    assert (evidence["track_number"], evidence["disc_number"], evidence["year"]) == (3, 1, 2001)


def test_catalog_save_drops_album_evidence_it_cannot_trust(monkeypatch):
    metadata = LibraryMetadata(version=1, tracks=[], playlists={}, settings={})
    fake_api = _fake_api(metadata)
    monkeypatch.setattr(catalog_search, "engine_api", lambda: fake_api)

    client = _make_app().test_client()
    base = {"artist": "Daft Punk", "title": "Digital Love", "confirm_video_id": "abcdefghijk"}
    client.post("/api/catalog/save", json={**base, "track_number": 3, "album_artist": "Daft Punk"})
    evidence = fake_api["queue_manager_dl"].add.call_args.args[0]["metadata_evidence"]
    # A position means nothing without the record it is a position on.
    assert not {"album", "album_artist", "track_number"} & set(evidence)

    client.post(
        "/api/catalog/save",
        json={**base, "album": "Discovery", "track_number": -1, "disc_number": "two", "year": 99, "album_artist": True},
    )
    evidence = fake_api["queue_manager_dl"].add.call_args.args[0]["metadata_evidence"]
    assert evidence["album"] == "Discovery"
    assert not {"album_artist", "track_number", "disc_number", "year"} & set(evidence)
