"""The pages channel (E5): content screens composed by the engine, validated against `pages.Page`.

Every answer below goes through the `contract` fixture (tests/conftest.py),
which validates it against the schema the route catalog declares, so these
tests only assert what the schema cannot: which Refs a card carries, that they
round-trip to what minted them, and that the titles exist in the clients'
Messages.
"""

import json
import re
import subprocess
from pathlib import Path

import pytest

from shared.media import media_paths
from shared import pages, product_hooks
from shared.api import app as api_app
from shared.identity.hardening import _rate_limiter
from shared.main import refs as main_refs
from shared.main.pages import cards
from shared.main.pages import search as search_page
from shared.collection.models import PLAYLIST_IDS, LibraryMetadata, Track
from shared.identity.multiuser_migration import ensure_multiuser_layout
from shared.refs import Ref
from shared.identity.user_context import user_context
from shared.collection.user_cores import get_user_core, reset_user_cores

ROOT = Path(__file__).resolve().parents[1]
CATALOGUES = {"shell": "ui_web/src/lib/i18n/shell/en.ts", "main": "ui_web/src/main/i18n/en.ts"}


@pytest.fixture
def client():
    _rate_limiter._events.clear()
    reset_user_cores()
    yield api_app.test_client()
    _rate_limiter._events.clear()


def _track(track_id, title):
    return Track(id=track_id, title=title, artist="Artist", album="Album", duration=200, file_hash=track_id,
                 original_filename=f"{track_id}.m4a", file_size=10, bitrate=128, format="m4a")


def _seed(**metadata):
    user_id = ensure_multiuser_layout()["user_id"]
    with user_context(user_id):
        library = get_user_core(user_id).library
        library.metadata = LibraryMetadata(version=1, settings={}, **metadata)
        assert library._save_metadata() is True
    return user_id


def _cards(page, section_id):
    return next(section["cards"] for section in page["sections"] if section["id"] == section_id)


def _messages(page):
    for section in page["sections"]:
        for message in (section.get("title"), section.get("note")):
            if message:
                yield message


# --- The model ---------------------------------------------------------------


def test_an_empty_section_is_never_sent_and_total_only_counts_what_is_missing():
    one = [pages.card("item:a", "A", actions=())]
    assert pages.section("s", "rows", []) is None
    assert pages.section("s", "rows", one, total=1)["total"] is None
    assert pages.section("s", "rows", one, total=5)["total"] == 5
    assert pages.page("home", None, [None, pages.section("s", "rows", one)])["sections"][0]["id"] == "s"


@pytest.mark.parametrize("value, expected", [
    ("2026-12-01T10:00:00+00:00", "2026-12-01"), ("2019", "2019"), (2019, "2019"), ("2019-07", "2019-07"),
    ("Mon, 01 Dec 2026", None), ("", None), (None, None), (0, None), ("0000", None),
])
def test_dates_are_calendar_dates_or_nothing(value, expected):
    assert pages.calendar_date(value) == expected


def test_an_unknown_page_is_a_404(client):
    response = client.get("/api/v1/pages/station:nothing-builds-this")
    assert response.status_code == 404 and response.get_json()["code"] == "page_unavailable"
    assert client.get("/api/v1/pages/not-a-ref").status_code == 404


# --- Search ------------------------------------------------------------------


def _search_body():
    def row(item_id, kind, source, title, **extra):
        return {"id": item_id, "type": kind, "source": source, "title": title, "subtitle": extra.get("artist", ""),
                "artist": extra.pop("artist", ""), "album": "", "duration": extra.pop("duration", None),
                "cover": extra.pop("cover", ""), "track_id": extra.pop("track_id", None),
                "external_ids": extra.pop("external_ids", {}), "raw": extra.pop("raw", {}),
                "action_state": {"in_library": extra.pop("in_library", False)}}

    items = [
        row("deezer:artist:1", "artist", "deezer", "Queen", cover="https://img.example/queen.jpg",
            external_ids={"deezer_artist_id": "1"}),
        row("library:track:t1", "library_track", "library", "Owned song", artist="Queen", duration=180,
            track_id="t1", in_library=True),
        row("deezer:track:9", "track", "deezer", "Bohemian Rhapsody", artist="Queen", duration=354,
            cover="https://img.example/opera.jpg", external_ids={"deezer_id": "9", "isrc": "GBUM71029604"}),
        row("youtube:dQw4w9WgXcQ", "track", "youtube", "A preview", artist="Someone", duration=212,
            external_ids={"youtube_id": "dQw4w9WgXcQ"}),
        row("deezer:album:5", "album", "deezer", "A Night at the Opera", artist="Queen",
            external_ids={"deezer_album_id": "5"}, raw={"deezer_artist_id": "1"}),
    ]
    return {
        "query": "queen", "items": items, "partial_failures": [{"source": "musicbrainz", "error": "timed out"}],
        "sections": [
            {"id": "top", "layout": "hero", "item_ids": ["deezer:artist:1"], "total": 1},
            {"id": "songs", "layout": "rows", "item_ids": ["library:track:t1", "deezer:track:9", "youtube:dQw4w9WgXcQ"],
             "total": 40},
            {"id": "albums", "layout": "grid", "item_ids": ["deezer:album:5"], "total": 1},
        ],
    }


def test_search_draws_the_search_services_sections_as_cards(client, monkeypatch):
    body = _search_body()
    monkeypatch.setattr("shared.main.catalog.search.search", lambda q, types, limit, quick=False: (body, True))

    page = client.get("/api/v1/pages/search?q=queen").get_json()

    assert page["kind"] == "search" and page["title"] == "queen" and page["partial"] is True
    assert [section["id"] for section in page["sections"]] == ["top", "songs", "albums"]
    assert _cards(page, "songs")[0]["ref"] == "item:t1"
    assert _cards(page, "songs")[0]["playable"]["media"] == "/api/v1/media/item:t1"
    assert _cards(page, "songs")[0]["badges"] == ["in_library"]
    assert all({"save", "favourite", "add_to_playlist"} <= set(card["actions"])
               for card in _cards(page, "songs"))
    assert _cards(page, "songs")[1]["playable"]["collection_keys"] == ["deezer:9", "isrc:GBUM71029604"]
    assert _cards(page, "songs")[2]["playable"]["collection_keys"] == ["yt:dQw4w9WgXcQ"]
    deezer, preview = (Ref.parse(card["ref"]) for card in _cards(page, "songs")[1:])
    assert media_paths.catalog_track_source(deezer.id) == {
        "title": "Bohemian Rhapsody", "artist": "Queen", "duration": 354,
        "evidence": {"deezer_id": "9", "isrc": "GBUM71029604"}}
    assert media_paths.catalog_track_source(preview.id) == {
        "video_id": "dQw4w9WgXcQ", "title": "A preview", "artist": "Someone", "duration": 212}
    assert next(s for s in page["sections"] if s["id"] == "songs")["total"] == 40
    artist = Ref.parse(_cards(page, "top")[0]["ref"])
    assert main_refs.catalog_artist(artist.id) == {"name": "Queen", "provider_id": "1"}
    assert _cards(page, "top")[0]["collection_keys"] == ["artist:deezer:1"]
    assert _cards(page, "top")[0]["artwork"].startswith("/api/v1/media/image/")
    album = Ref.parse(_cards(page, "albums")[0]["ref"])
    assert main_refs.catalog_album(album.id) == {
        "title": "A Night at the Opera", "artist": "Queen", "provider_id": "5", "artist_provider_id": "1"}
    assert body == _search_body(), "the cached body is shared by every account and must not change"


def test_youtube_text_search_falls_back_to_music_without_using_music_catalog_or_account(client, monkeypatch):
    def forbidden(*args, **kwargs):
        pytest.fail("YouTube Pages must be query-only")

    calls = []

    def search(_factory, query, *, limit, use_ytmusic, enrich):
        calls.append((query, limit, use_ytmusic, enrich))
        row = {"id": "dQw4w9WgXcQ", "title": "Band - Song", "channel": "Band", "duration": 215}
        return [row, row, {"id": "playlist-not-a-video", "title": "Playlist"}] if use_ytmusic else []

    monkeypatch.setattr(cards, "with_account", forbidden)
    monkeypatch.setattr(search_page.catalog_search, "search", forbidden)
    monkeypatch.setattr(search_page.youtube_lookup, "search", search)
    response = client.get("/api/v1/pages/search", query_string={"q": "Band + Song", "mode": "youtube"})
    assert response.status_code == 200
    assert calls == [("Band + Song", 20, False, True), ("Band + Song", 20, True, False)]
    result, = _cards(response.get_json(), "youtube")
    assert result["catalog"]["external_ids"] == {"youtube_id": "dQw4w9WgXcQ"}
    assert {"play", "add_to_queue", "download"} <= set(result["actions"])
    assert result["playable"]["collection_keys"] == ["yt:dQw4w9WgXcQ"]
    assert media_paths.catalog_track_source(Ref.parse(result["ref"]).id)["video_id"] == "dQw4w9WgXcQ"


@pytest.mark.parametrize("provider_row", [
    {"id": "dQw4w9WgXcQ", "title": "Band - Song", "channel": "Band"},
    None,
])
def test_youtube_video_lookup_keeps_exact_playback_identity(client, monkeypatch, provider_row):
    def peek(_factory, target, key):
        assert target == key == "dQw4w9WgXcQ"
        return provider_row

    def forbidden(*args, **kwargs):
        pytest.fail("Exact video lookup must never issue a text search")

    monkeypatch.setattr(search_page.youtube_lookup, "peek", peek)
    monkeypatch.setattr(search_page.youtube_lookup, "search", forbidden)
    response = client.get("/api/v1/pages/search?q=dQw4w9WgXcQ&mode=youtube_video")
    assert response.status_code == 200
    result, = _cards(response.get_json(), "youtube_video")
    assert media_paths.catalog_track_source(Ref.parse(result["playable"]["ref"]).id)["video_id"] == "dQw4w9WgXcQ"


def test_youtube_video_lookup_rejects_mismatches_and_invalid_ids(client, monkeypatch):
    monkeypatch.setattr(search_page.youtube_lookup, "peek", lambda *_: {"id": "abcdefghi12", "title": "Wrong"})
    assert client.get("/api/v1/pages/search?q=dQw4w9WgXcQ&mode=youtube_video").status_code == 502
    assert client.get("/api/v1/pages/search?q=https://example.com/&mode=youtube_video").status_code == 400
    assert client.get("/api/v1/pages/search?q=abcdefghijé&mode=youtube_video").status_code == 400
    assert client.get("/api/v1/pages/search?q=hello&mode=other").status_code == 400


def test_youtube_search_empty_and_provider_failure_are_distinct(client, monkeypatch):
    monkeypatch.setattr(search_page.youtube_lookup, "search", lambda *args, **kwargs: [])
    assert client.get("/api/v1/pages/search?q=hello&mode=youtube").get_json()["sections"] == []

    def unavailable(*args, **kwargs):
        raise OSError("provider unavailable")

    monkeypatch.setattr(search_page.youtube_lookup, "search", unavailable)
    response = client.get("/api/v1/pages/search?q=hello&mode=youtube")
    assert response.status_code == 502
    assert response.get_json()["code"] == "page_unavailable"


def test_a_short_query_is_an_empty_search_page(client, monkeypatch):
    monkeypatch.setattr("shared.main.catalog.search.search", pytest.fail)
    page = client.get("/api/v1/pages/search?q=q").get_json()
    assert page["sections"] == [] and page["title"] == "q"


def test_a_catalog_song_without_identity_keeps_playback_without_collection_actions():
    card = cards.song({"type": "track", "title": "Song", "artist": "Artist"})
    assert "play" in card["actions"]
    assert not {"save", "favourite", "add_to_playlist"}.intersection(card["actions"])


def test_a_signed_in_account_sees_its_own_songs_as_collection_items(client, monkeypatch):
    from shared.collection.items import Collection

    body = _search_body()
    monkeypatch.setattr("shared.main.catalog.search.search", lambda q, types, limit, quick=False: (body, True))
    monkeypatch.setattr("shared.identity.user_context.current_user_id", lambda: "ana")

    def annotate(self, value):
        value["items"][2]["item_id"] = "it-9"
        return value

    monkeypatch.setattr(Collection, "__init__", lambda self, db=None: None)
    monkeypatch.setattr(Collection, "annotate_catalog", annotate)
    page = client.get("/api/v1/pages/search?q=queen").get_json()
    assert _cards(page, "songs")[1]["ref"] == "item:it-9"
    assert "item_id" not in body["items"][2]


# --- Catalog artist and album --------------------------------------------------


def test_the_artist_page_comes_from_the_catalog_profile(client, monkeypatch):
    asked = []

    def profile(name, deezer_id=None):
        asked.append((name, deezer_id))
        return {
            "name": name, "deezer_id": "1", "metadata": {"name": "Queen", "picture": "https://img.example/q.jpg"},
            "top_tracks": [{"type": "track", "source": "deezer", "title": f"Song {n}", "artist": "Queen",
                            "duration": 200, "external_ids": {"deezer_id": str(n)}, "action_state": {}}
                           for n in range(12)],
            "albums": [{"deezer_id": "5", "title": "Opera", "cover": "https://img.example/o.jpg", "year": 1975,
                        "release_date": "1975-11-21", "record_type": "album"}],
            "singles_eps": [], "latest_release": None,
            "related_artists": [{"deezer_id": "2", "name": "Bowie", "picture": "", "nb_fans": 1}],
            "partial_failures": [],
        }, False

    monkeypatch.setattr("shared.main.catalog.profiles.artist_profile", profile)
    ref = main_refs.catalog_artist_ref("queen", "1")

    page = client.get(f"/api/v1/pages/{ref}").get_json()

    assert asked == [("queen", "1")]
    assert page["kind"] == "catalog_artist" and page["ref"] == str(ref) and page["title"] == "Queen"
    assert [section["id"] for section in page["sections"]] == ["top_tracks", "albums", "related"]
    top = next(section for section in page["sections"] if section["id"] == "top_tracks")
    assert len(top["cards"]) == 12 and top["cards"][0]["index"] == 1
    assert _cards(page, "albums")[0]["date"] == "1975-11-21"
    assert main_refs.catalog_album(Ref.parse(_cards(page, "albums")[0]["ref"]).id)["artist_provider_id"] == "1"
    assert main_refs.catalog_artist(Ref.parse(_cards(page, "related")[0]["ref"]).id)["name"] == "Bowie"


def test_the_album_page_numbers_its_tracks_and_marks_what_the_library_holds(client, monkeypatch):
    def profile(name, artist=None, deezer_id=None, artist_deezer_id=""):
        return {
            "title": "Opera", "artist": "Queen", "artist_deezer_id": "1", "cover": "", "year": 1975,
            "release_date": "1975-11-21", "label": "EMI", "deezer_id": "5", "partial_failures": [],
            "tracklist": [{"type": "track", "source": "deezer", "title": "Death on Two Legs", "artist": "Queen",
                           "duration": 223, "external_ids": {"deezer_id": "11"}, "raw": {"track_number": 1},
                           "action_state": {}},
                          {"type": "track", "source": "deezer", "title": "Lazing", "artist": "Queen",
                           "duration": 68, "external_ids": {"deezer_id": "12"}, "raw": {"track_number": 2},
                           "action_state": {}}],
            "more_by_artist": [{"deezer_id": "6", "title": "Day at the Races", "cover": "", "year": 1976}],
        }, False

    def owned(body, tracks, db):
        body = {**body, "tracklist": [dict(row) for row in body["tracklist"]]}
        body["tracklist"][1].update(track_id="t12", action_state={"in_library": True})
        return body

    monkeypatch.setattr("shared.main.catalog.profiles.album_profile", profile)
    monkeypatch.setattr("shared.main.catalog.reconciliation.annotate_owned_recordings", owned)
    monkeypatch.setattr("shared.main.catalog.search.library_tracks", lambda: [])
    ref = main_refs.catalog_album_ref("Opera", "Queen", "5", "1")

    page = client.get(f"/api/v1/pages/{ref}").get_json()

    assert page["header"]["date"] == "1975-11-21" and page["header"]["subtitle"] == "Queen"
    tracks = _cards(page, "tracks")
    assert [card["index"] for card in tracks] == [1, 2]
    assert tracks[0]["ref"].startswith("catalog_track:") and tracks[1]["ref"] == "item:t12"
    more = next(s for s in page["sections"] if s["id"] == "more_by_artist")
    assert more["title"] == {"catalogue": "main", "key": "album.moreBy", "params": {"artist": "Queen"}}


@pytest.mark.parametrize("ident", ["x", "AQ", main_refs.catalog_album_ref("A").id])
def test_a_catalog_artist_id_the_engine_did_not_mint_is_a_404(client, ident):
    assert client.get(f"/api/v1/pages/catalog_artist:{ident}").status_code == 404


# --- Podcast show ----------------------------------------------------------------


FEED = "https://feeds.example/show.xml"


def _feed(monkeypatch, next_after=None):
    from shared.main.podcasts.rss import FeedPage

    read = []
    monkeypatch.setattr("shared.main.podcasts.episodes.assert_safe_http_url", lambda url: None)
    monkeypatch.setattr("shared.main.podcasts.episodes.fetch_feed_body",
                        lambda url, after=0: read.append((url, after)) or FeedPage(b"<rss/>", next_after))
    monkeypatch.setattr("shared.main.podcasts.episodes.parse_feed", lambda xml, url: (
        {"title": "The Show", "author": "Host", "image_url": "https://img.example/show.jpg"},
        [{"guid": "g1", "title": "Episode 1", "published": "2026-12-01T10:00:00+00:00",
          "enclosure_url": "https://cdn.example/e1.mp3", "duration_sec": 1800, "image": ""}]))
    return read


def test_the_show_page_lists_episodes_that_play_from_the_media_channel(client, monkeypatch):
    read = _feed(monkeypatch, next_after=50)
    ref = main_refs.show_ref(FEED)

    page = client.get(f"/api/v1/pages/{ref}").get_json()

    assert read == [(FEED, 0)]
    assert page["kind"] == "show" and page["title"] == "The Show" and page["cursor"] == "50"
    assert page["header"]["actions"] == ["subscribe"]
    episode = _cards(page, "episodes")[0]
    assert episode["date"] == "2026-12-01" and episode["playable"]["duration"] == 1800
    assert main_refs.episode_enclosure(Ref.parse(episode["ref"]).id) == "https://cdn.example/e1.mp3"
    assert product_hooks.media_audio("episode") is not None

    client.get(f"/api/v1/pages/{ref}?cursor=50")
    assert read[-1] == (FEED, 50)
    assert client.get(f"/api/v1/pages/{ref}?cursor=-1").status_code == 400
    assert client.get(f"/api/v1/pages/{ref}?cursor=x").status_code == 400


def test_a_show_the_engine_did_not_sign_is_never_fetched(client, monkeypatch):
    read = _feed(monkeypatch)
    forged = Ref("show", main_refs.show_ref(FEED).id[:-2] + "AA")
    assert client.get(f"/api/v1/pages/{forged}").status_code == 404
    assert read == []


def test_podcast_page_keeps_followed_shows_when_one_chart_fails(client, monkeypatch):
    from shared.main.podcasts import directory

    _seed(tracks=[], playlists={}, podcast_subscriptions=[{"id": "p1", "title": "The Show", "rss_url": FEED}])
    monkeypatch.setattr(directory, "load_discovery_settings", lambda: {"podcast_country": "es"})

    def unavailable(country, limit):
        assert (country, limit) == ("es", 20)
        raise directory.DirectoryUnavailable

    monkeypatch.setattr(directory, "top_episodes", unavailable)
    monkeypatch.setattr(directory, "top_shows", lambda country, limit: [
        {"feed_url": "https://example.com/chart.rss", "title": "In the charts",
         "genres": [{"id": "1", "name": "History"}]},
        {"feed_url": "https://example.com/other.rss", "title": "Other",
         "genres": [{"id": "2", "name": "Arts"}]},
    ])
    page = client.get("/api/v1/pages/podcasts?genre=1").get_json()

    assert "podcast_directory" in client.get("/api/session").get_json()["capabilities"]
    assert page["kind"] == "podcasts" and page["partial"]
    assert page["podcasts"] == {
        "country": "es", "countries": sorted(directory.PODCAST_COUNTRIES),
        "genres": [{"id": "2", "name": "Arts"}, {"id": "1", "name": "History"}],
        "unavailable": ["top_episodes"],
    }
    assert _cards(page, "followed")[0]["actions"] == ["open", "unsubscribe"]
    assert [row["title"] for row in _cards(page, "top_shows")] == ["In the charts"]


def test_podcast_search_prefers_followed_shows_and_deduplicates_both_ids(client, monkeypatch):
    from shared.main.podcasts import directory

    local_feed = "https://example.com/local.rss"
    new_feed = "https://example.com/new.rss"
    _seed(tracks=[], playlists={}, podcast_subscriptions=[
        {"id": "local", "title": "Local", "author": "Björk", "rss_url": local_feed, "itunes_collection_id": "11"},
        {"id": "remote", "title": "Already followed", "rss_url": FEED, "itunes_collection_id": "22"},
    ])

    def search(query, country, limit):
        assert (query, country, limit) == ("bjork", "mx", 20)
        return [{"feed_url": feed, "itunes_collection_id": directory_id, "title": title} for feed, directory_id, title in (
            (local_feed, "11", "Local from directory"),
            ("https://example.com/redirected.rss", "22", "Followed from directory"),
            (new_feed, "33", "New"),
            (new_feed, "34", "Same feed"),
            ("https://example.com/new-copy.rss", "33", "Same directory ID"),
        )]

    monkeypatch.setattr(directory, "search", search)
    page = client.get("/api/v1/pages/podcasts?q=bjork&country=mx").get_json()
    assert [card["title"] for card in _cards(page, "search")] == ["Local", "Already followed", "New"]
    assert _cards(page, "search")[1]["ref"] == str(main_refs.show_ref(FEED))

    def unavailable(*_):
        raise directory.DirectoryUnavailable

    monkeypatch.setattr(directory, "search", unavailable)
    degraded = client.get("/api/v1/pages/podcasts?q=bjork&country=mx").get_json()
    assert [card["title"] for card in _cards(degraded, "search")] == ["Local"]
    assert degraded["partial"] and degraded["podcasts"]["unavailable"] == ["search"]


def test_podcast_chart_episode_resolves_to_media_only_when_opened(client, monkeypatch):
    from shared.main.podcasts import directory

    monkeypatch.setattr(directory, "top_shows", lambda *_: [])
    monkeypatch.setattr(directory, "top_episodes", lambda *_: [
        {"episode_id": "900", "itunes_collection_id": "123", "title": "Chapter"},
    ])
    lookups = []

    def lookup(country, show_id, episode_id):
        lookups.append((country, show_id, episode_id))
        return {"show_title": "The Show", "feed_url": FEED,
                "episode": {"guid": "g900", "enclosure_url": "https://cdn.example/e900.mp3"}}

    monkeypatch.setattr(directory, "lookup_episode", lookup)
    page = client.get("/api/v1/pages/podcasts?country=es").get_json()
    chart = _cards(page, "top_episodes")[0]
    assert chart["playable"] is None and lookups == []
    ref = Ref.parse(chart["ref"])
    assert ref.kind == "podcast_chart_episode"
    assert client.get("/api/v1/pages/podcast_chart_episode:unsigned").status_code == 404
    assert lookups == []

    result = client.get(f"/api/v1/pages/{ref}").get_json()
    assert lookups == [("es", "123", "900")]
    card = _cards(result, "episodes")[0]
    assert result["kind"] == "podcast_chart_episode" and card["subtitle"] == "The Show"
    episode_ref = Ref.parse(card["ref"])
    assert main_refs.episode_source(episode_ref.id) == ("https://cdn.example/e900.mp3", FEED)
    assert card["playable"]["media"] == f"/api/v1/media/{episode_ref}"

    monkeypatch.setattr(directory, "lookup_episode", lambda *_: {
        "show_title": "Unsafe", "feed_url": FEED, "episode": {"enclosure_url": "http://127.0.0.1/audio"},
    })
    assert client.get(f"/api/v1/pages/{ref}").status_code == 404


# --- Home --------------------------------------------------------------------------


@pytest.mark.parametrize("kind, library_path, title", [("artist", "artists", "Artist"), ("album", "albums", "Album")])
def test_a_web_library_bookmark_opens_and_can_be_removed_via_its_ref(client, kind, library_path, title):
    _seed(tracks=[_track("a", "First")], playlists={})
    source = client.get(f"/api/library/{library_path}").get_json()[library_path][0]
    entry = {"kind": kind, "name": title, "artist": "Artist" if kind == "album" else "",
             "destination": f"/{kind}/{title}?view=library&{kind}_id={source['id']}"}
    assert client.put("/api/library/saved-entities", json={"entry": entry, "saved": True}).status_code == 200

    bookmark, = client.get("/api/v1/sync").get_json()["saved_entities"]
    assert bookmark["ref"] == f"{kind}:{source['id']}"
    page = client.get(f"/api/v1/pages/{bookmark['ref']}").get_json()
    assert page["kind"] == kind and page["ref"] == bookmark["ref"]
    assert page["header"]["collection_keys"] == bookmark["keys"]
    track, = _cards(page, "tracks")
    assert track["title"] == "First" and track["playable"]["ref"] == "file:a"

    answer = client.post("/api/v1/commands/unsave", json={"ref": bookmark["ref"]},
                         headers={"Idempotency-Key": "remove-bookmark"})
    assert answer.status_code == 200 and answer.get_json()["status"] == "done"
    assert client.get("/api/library/saved-entities").get_json()["entities"] == []


def test_home_holds_what_the_car_home_browses(client):
    _seed(tracks=[_track("a", "First"), _track("b", "Second")], playlists={"Road": ["a"], "Gym": ["b"]},
          podcast_subscriptions=[{"id": "p1", "title": "The Show", "author": "Host", "rss_url": FEED}])

    page = client.get("/api/v1/pages/home").get_json()

    assert page["kind"] == "home" and page["title"] is None
    playlist_ids = client.get("/api/library").get_json()["settings"][PLAYLIST_IDS]
    assert [card["ref"] for card in _cards(page, "playlists")] == [
        f"playlist:{playlist_ids['Road']}", f"playlist:{playlist_ids['Gym']}"]
    show = _cards(page, "shows")[0]
    assert main_refs.show_feed(Ref.parse(show["ref"]).id) == FEED and show["actions"] == ["open", "unsubscribe"]
    assert {card["title"] for card in _cards(page, "recently_added")} == {"First", "Second"}
    assert all(card["playable"]["media"] == media_paths.audio_path(card["ref"])
               for card in _cards(page, "recently_added"))

    # The car home's browsable entries are collection screens a client draws
    # from Sync, except playlists and shows: those are on this page.
    car = client.get("/api/car/items/playlists").get_json()["items"]
    assert {row["title"] for row in car} == {card["title"] for card in _cards(page, "playlists")}
    car = client.get("/api/car/items/podcasts").get_json()["items"]
    assert {row["title"] for row in car} == {card["title"] for card in _cards(page, "shows")}


# --- What every page promises ----------------------------------------------------


def _dictionary(path):
    script = ("const src = require('fs').readFileSync(process.argv[1], 'utf8')"
              ".replace(/export type[\\s\\S]*$/, '').replace(/^[\\s\\S]*?export const en\\s*=\\s*/, '')"
              ".replace(/;\\s*$/, '');"
              "process.stdout.write(JSON.stringify(eval('(' + src + ')')));")
    return json.loads(subprocess.run(["node", "-e", script, str(ROOT / path)], check=True,
                                     capture_output=True, text=True).stdout)


def _lookup(dictionary, key):
    value = dictionary
    for part in key.split("."):
        value = value.get(part) if isinstance(value, dict) else None
    return value


def test_every_section_title_is_a_message_the_clients_have(client, monkeypatch):
    body = _search_body()
    body["sections"].append({"id": "artists", "layout": "grid_round", "item_ids": ["deezer:artist:1"], "total": 1})
    monkeypatch.setattr("shared.main.catalog.search.search", lambda q, types, limit, quick=False: (body, True))
    _seed(tracks=[_track("a", "First")], playlists={"Road": ["a"]},
          podcast_subscriptions=[{"id": "p1", "title": "The Show", "author": "Host", "rss_url": FEED}])
    drawn = [client.get("/api/v1/pages/search?q=queen").get_json(), client.get("/api/v1/pages/home").get_json()]
    emitted = [message for page in drawn for message in _messages(page)]
    # Titles of sections these two pages did not draw, as the builders write them.
    for path in (ROOT / "shared/main/pages").glob("*.py"):
        for catalogue, key in re.findall(r'pages\.message\("(\w+)", "([\w.]+)"', path.read_text()):
            emitted.append({"catalogue": catalogue, "key": key, "params": None})
    emitted += [{"catalogue": "main", "key": key, "params": {}} for key in search_page._TITLES.values()]
    dictionaries = {name: _dictionary(path) for name, path in CATALOGUES.items()}
    for message in emitted:
        text = _lookup(dictionaries[message["catalogue"]], message["key"])
        assert isinstance(text, str), message
        if message["params"] is not None:
            assert set(re.findall(r"\{(\w+)\}", text)) == set(message["params"]), message


def test_every_action_a_card_offers_is_in_the_contract():
    from scripts.contract.schema import registry

    allowed = set(registry().definition("pages.Action")[1]["enum"])
    for name in ("OWNED_SONG", "CATALOG_SONG", "ARTIST", "ALBUM", "PLAYLIST", "EPISODE"):
        assert set(getattr(cards, name)) <= allowed, name


def test_every_page_kind_is_registered():
    from scripts.contract.schema import registry

    kinds = set(registry().definition("pages.PageKind")[1]["enum"])
    assert kinds == set(pages._named) | set(pages._by_kind)


def _discovery_release(album_id="21", **fields):
    return {
        "id": f"deezer:album:{album_id}", "type": "album", "source": "deezer", "title": f"Release {album_id}",
        "artist": "Queen", "release_date": "2026-12-01", "record_type": "single", "is_new": True,
        "external_ids": {"deezer_album_id": album_id, "deezer_artist_id": "1"},
        **fields,
    }


def test_discover_projects_ordered_shelves_with_existing_refs_and_feedback(client, monkeypatch):
    from shared.identity.user_context import current_user_id
    from shared.main.listening import discovery_feed

    user_id = _seed(tracks=[], playlists={})
    calls = []
    video_row = {
        "id": "youtube:dQw4w9WgXcQ", "source": "youtube_related", "title": "Related song", "artist": "Queen",
        "artists": ["Queen", "Guest"], "external_ids": {"youtube_id": "dQw4w9WgXcQ"},
        "recommendation_identity": "music:youtube:dQw4w9WgXcQ",
    }
    deezer_row = {
        "id": "deezer:9", "source": "taste_artist_seed", "title": "Another song", "artist": "Queen",
        "deezer_id": "9", "recommendation_identity": "music:deezer:9",
        "external_ids": {"deezer_artist_id": "1"},
    }
    artist_row = {
        "id": "deezer:artist:1", "type": "artist", "source": "deezer", "title": "Queen",
        "external_ids": {"deezer_artist_id": "1"},
    }
    body = {
        "generated_at": 123, "revalidating": True, "browse_error": True,
        "items": [deezer_row, video_row],
        "sections": [
            {"id": "taste", "title_key": "more_like", "title_params": {"artist": "Bowie"},
             "reason_key": "because_listen", "reason_params": {"artist": "Bowie"},
             "item_ids": [video_row["id"], deezer_row["id"], video_row["id"]]},
        ],
        "browse_sections": [
            {"id": "release_radar", "popular": False, "items": [_discovery_release(reason_artist="Bowie")]},
            {"id": "artists", "popular": False, "items": [artist_row]},
        ],
    }

    def read_feed(limit, *, refresh_requested):
        calls.append((current_user_id(), limit, refresh_requested))
        return body, 200

    monkeypatch.setattr(discovery_feed, "read_feed", read_feed)
    response = client.get("/api/v1/pages/discover?refresh=1&limit=100")
    page = response.get_json()
    assert calls == [(user_id, 16, True)]
    assert response.status_code == 200 and response.cache_control.private and response.cache_control.no_cache
    assert "Authorization" in response.vary
    assert (page["kind"], page["generated_at"], page["revalidating"], page["partial"]) == ("discover", 123, True, True)
    assert [section["id"] for section in page["sections"]] == ["release_radar", "artists", "taste"]
    radar, artists, taste = page["sections"]
    assert taste["title"] == pages.message("shell", "searchHome.moreLike", artist="Bowie")
    assert taste["note"] == pages.message("shell", "searchHome.reasonMoreLike")
    first, second = taste["cards"]
    assert [first["title"], second["title"]] == ["Related song", "Another song"]
    assert media_paths.catalog_track_source(Ref.parse(first["ref"]).id)["video_id"] == "dQw4w9WgXcQ"
    assert media_paths.catalog_track_source(Ref.parse(second["ref"]).id)["evidence"] == {"deezer_id": "9"}
    assert {"not_interested", "less_from_artist"} <= set(first["actions"])
    assert first["feedback_ref"] != second["feedback_ref"]
    release = radar["cards"][0]
    assert release["badges"] == ["new"] and release["date"] == "2026-12-01"
    assert release["note"] == pages.message("shell", "searchHome.similarTo", artist="Bowie")
    assert main_refs.catalog_album(Ref.parse(release["ref"]).id)["provider_id"] == "21"
    assert main_refs.catalog_artist(Ref.parse(artists["cards"][0]["ref"]).id)["provider_id"] == "1"
    assert first["feedback_artist_ref"] == second["feedback_artist_ref"] == release["feedback_artist_ref"]
    assert release["feedback_artist_ref"] == artists["cards"][0]["feedback_artist_ref"]
    assert "item_id" not in video_row and "deezer_id" not in deezer_row["external_ids"]


def test_discover_cold_and_unavailable_states(client, monkeypatch):
    from shared.main.listening import discovery_feed

    body = {"needs_seed": True, "browse_sections": [
        {"id": "albums", "popular": True, "items": [_discovery_release()]},
    ], "profile": {"learning_enabled": False}}

    def read_feed(limit, *, refresh_requested):
        assert (limit, refresh_requested) == (10, False)
        return body, 502 if body.get("error") else 200

    monkeypatch.setattr(discovery_feed, "read_feed", read_feed)
    page = client.get("/api/v1/pages/discover?limit=invalid&refresh=true").get_json()
    assert page["notice"] == pages.message("main", "searchHome.coldHint")
    assert page["sections"][0]["title"] == pages.message("shell", "searchHome.popularAlbums")
    assert "feedback_artist_ref" not in page["sections"][0]["cards"][0]
    body["browse_sections"] = []
    assert client.get("/api/v1/pages/discover").get_json()["notice"] == pages.message("main", "searchHome.empty")
    body["revalidating"] = True
    assert "notice" not in client.get("/api/v1/pages/discover").get_json()
    body["error"] = "Discovery feed unavailable"
    response = client.get("/api/v1/pages/discover")
    assert response.status_code == 502 and response.get_json()["code"] == "page_unavailable"


def test_new_releases_is_independent_of_home_and_keeps_legacy_limits(client, monkeypatch):
    from shared.main.listening import discovery_feed

    _seed(tracks=[], playlists={})
    calls = []

    def build_releases(*, limit, refresh):
        calls.append((limit, refresh))
        return {"generated_at": 456, "items": [_discovery_release("22"), _discovery_release()], "revalidating": True}

    monkeypatch.setattr(discovery_feed, "build_home_new_releases", build_releases)
    assert client.get("/api/v1/pages/home").status_code == 200
    assert calls == []
    response = client.get("/api/v1/pages/new_releases?limit=0&refresh=1")
    page = response.get_json()
    assert (page["kind"], page["generated_at"], page["revalidating"]) == ("new_releases", 456, True)
    assert [card["title"] for card in _cards(page, "new_releases")] == ["Release 22", "Release 21"]
    assert all("feedback_artist_ref" not in card for card in _cards(page, "new_releases"))
    client.get("/api/v1/pages/new_releases?limit=100")
    client.get("/api/v1/pages/new_releases?limit=-1")
    assert calls == [(12, True), (24, False), (4, False)]
    assert "discovery_pages" in client.get("/api/session").get_json()["capabilities"]


def test_discovery_pages_require_library_read(client, monkeypatch):
    from shared.identity import hardening

    monkeypatch.setattr(hardening, "request_account_scopes", lambda: {hardening.SCOPE_PLAYBACK_CONTROL})
    for name in ("discover", "new_releases"):
        response = client.get(f"/api/v1/pages/{name}")
        assert response.status_code == 403
        assert response.get_json()["required_scopes"] == [hardening.SCOPE_LIBRARY_READ]
