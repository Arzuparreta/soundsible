"""The sync channel (E7): the account's collection in one document, with a cursor.

Every 200 answer goes through the `contract` fixture (tests/conftest.py) and is
validated against `sync.SyncDocument`; these tests assert what the schema
cannot: that the Refs name what they should, and that the cursor changes with
every part of the document and with nothing else.
"""

import hashlib
import uuid

import pytest

from shared.media import media_paths
from shared import product_hooks
from shared.api import app as api_app
from shared.database import instance_db
from shared.identity.hardening import _rate_limiter
from shared.main import refs as main_refs
from shared.collection.models import PLAYLIST_IDS, LibraryMetadata, Track
from shared.identity.multiuser_migration import ensure_multiuser_layout
from shared.refs import Ref
from shared.identity.user_context import user_context
from shared.collection.user_cores import get_user_core, reset_user_cores

FEED = "https://feeds.example.com/show.xml"
VIDEO = "dQw4w9WgXcQ"


@pytest.fixture
def client():
    _rate_limiter._events.clear()
    reset_user_cores()
    yield api_app.test_client()
    _rate_limiter._events.clear()


def _track(track_id, title):
    return Track(id=track_id, title=title, artist="Artist", album="Album", duration=200, file_hash=track_id,
                 original_filename=f"{track_id}.m4a", file_size=10, bitrate=128, format="m4a")


@pytest.fixture
def account(client):
    user_id = ensure_multiuser_layout()["user_id"]
    with user_context(user_id):
        library = get_user_core(user_id).library
        library.metadata = LibraryMetadata(
            version=1, tracks=[_track("a", "First"), _track("b", "Second")], playlists={"Road": ["b", "a"]},
            settings={}, podcast_subscriptions=[{"id": "p1", "title": "The Show", "author": "Host", "rss_url": FEED}])
        assert library._save_metadata() is True
    return user_id


def _command(client, verb, ref):
    answer = client.post(f"/api/v1/commands/{verb}", json={"ref": ref}, headers={"Idempotency-Key": uuid.uuid4().hex})
    assert answer.status_code == 200, answer.get_json()


def test_the_document_holds_the_collection_with_a_ref_on_everything_a_client_opens(client, account):
    _command(client, "save", str(media_paths.catalog_track_ref(VIDEO, "Saved", "Someone", 180)))
    _command(client, "save", str(main_refs.catalog_artist_ref("Björk", "42")))

    doc = client.get("/api/v1/sync").get_json()

    files = {row["id"]: row for row in doc["files"]}
    assert set(files) == {"a", "b"}
    assert files["a"]["file_ref"] == "file:a"
    items = {row["title"]: row for row in doc["items"]}
    assert items["First"]["ref"] == f"item:{files['a']['item_id']}"
    preview = items["Saved"]
    assert preview["source"] == "preview" and preview["ref"] == f"item:{preview['item_id']}"
    assert [song["item_id"] for song in doc["saved"]] == [preview["item_id"]]

    playlist_id = doc["settings"][PLAYLIST_IDS]["Road"]
    assert doc["playlists"] == [{"ref": f"playlist:{playlist_id}", "name": "Road",
                                 "items": [items["Second"]["ref"], items["First"]["ref"]]}]
    show = doc["shows"][0]
    assert main_refs.show_feed(Ref.parse(show["ref"]).id) == FEED and show["id"] == "p1"
    bookmark = doc["saved_entities"][0]
    assert main_refs.catalog_artist(Ref.parse(bookmark["ref"]).id) == {"provider_id": "42", "name": "Björk"}


def test_an_unchanged_collection_answers_304_to_its_cursor(client, account):
    first = client.get("/api/v1/sync")
    cursor = first.get_json()["cursor"]
    assert first.headers["ETag"] == f'W/"{cursor}"'
    assert first.headers["Cache-Control"] == "private, no-cache"

    again = client.get(f"/api/v1/sync?cursor={cursor}")
    assert again.status_code == 304 and not again.data
    assert client.get("/api/v1/sync", headers={"If-None-Match": first.headers["ETag"]}).status_code == 304
    assert client.get("/api/v1/sync?cursor=stale").status_code == 200


@pytest.mark.parametrize("change", ["song", "bookmark", "playlist", "show"])
def test_every_part_of_the_document_moves_the_cursor(client, account, change):
    cursor = client.get("/api/v1/sync").get_json()["cursor"]
    if change == "song":
        _command(client, "favourite", "item:a")
    elif change == "bookmark":
        _command(client, "save", str(main_refs.catalog_album_ref("Homogenic", "Björk", "7")))
    elif change == "playlist":
        assert client.post("/api/library/playlists", json={"name": "Gym"}).status_code in (200, 201)
    else:
        _command(client, "unsubscribe", str(main_refs.show_ref(FEED)))

    answer = client.get(f"/api/v1/sync?cursor={cursor}")
    assert answer.status_code == 200 and answer.get_json()["cursor"] != cursor


def test_contract_v0_reads_the_same_snapshot(client, account):
    v0 = client.get("/api/library/collection")
    doc = client.get("/api/v1/sync").get_json()
    body = v0.get_json()
    assert [row["item_id"] for row in body["items"]] == [row["item_id"] for row in doc["items"]]
    assert body["playlists"] == {"Road": [Ref.parse(ref).id for ref in doc["playlists"][0]["items"]]}
    assert client.get("/api/library/collection", headers={"If-None-Match": v0.headers["ETag"]}).status_code == 304


def test_a_bookmark_of_a_library_album_opens_the_librarys_album(client, account):
    from shared.main.collection import saved_entities

    with user_context(account):
        saved_entities.set_saved({"kind": "album", "name": "Album", "artist": "Artist",
                                  "destination": "/album/Album?album_id=al-1"}, True)
    assert client.get("/api/v1/sync").get_json()["saved_entities"][0]["ref"] == "album:al-1"


def test_reading_the_collection_needs_library_read(client, account):
    raw = uuid.uuid4().hex
    instance_db().create_auth_token(str(uuid.uuid4()), hashlib.sha256(raw.encode()).hexdigest(), name="test",
                                    kind="agent", scopes=["playback:control"], user_id=account)
    assert client.get("/api/v1/sync", headers={"Authorization": f"Bearer {raw}"}).status_code == 403


def test_without_a_product_keeping_a_collection_there_is_no_document(client, account, monkeypatch):
    monkeypatch.setattr(product_hooks, "_sync", None)
    answer = client.get("/api/v1/sync")
    assert answer.status_code == 404 and answer.get_json()["code"] == "sync_unavailable"


def test_the_document_is_gzipped_for_a_client_that_accepts_it(client, account):
    import gzip
    import json

    plain = client.get("/api/v1/sync")
    packed = client.get("/api/v1/sync", headers={"Accept-Encoding": "gzip, br"})
    assert "Content-Encoding" not in plain.headers
    assert packed.headers["Content-Encoding"] == "gzip" and "Accept-Encoding" in packed.headers["Vary"]
    assert json.loads(gzip.decompress(packed.data)) == plain.get_json()


def test_sync_projects_local_catalog_identities_and_order(client, account):
    from dataclasses import replace

    from shared.collection.library_catalog import album_id, artist_id

    disc_two = replace(_track("disc-two", "First alphabetically"), disc_number=2, track_number=1)
    disc_one = replace(_track("disc-one", "Second alphabetically"), disc_number=1, track_number=3,
                       artists=["Artist", "Guest"])
    compilation = replace(_track("compilation", "Compilation"), is_compilation=True)
    episode = replace(_track("episode", "Episode"), artist="Host", album="Show", media_kind="podcast_episode")
    other_record = replace(_track("other", "Other"), artist="Other artist")
    with user_context(account):
        library = get_user_core(account).library
        library.metadata.tracks = [disc_two, compilation, episode, disc_one, other_record]
        assert library._save_metadata()

    _command(client, "save", str(media_paths.catalog_track_ref(VIDEO, "Online", "Preview Artist", 180)))
    _command(client, "save", str(main_refs.catalog_artist_ref("Bookmark Artist", "42")))
    doc = client.get("/api/v1/sync").get_json()

    albums = doc["albums"]
    artists = doc["artists"]
    assert [group["ref"] for group in albums] == [
        f"album:{album_id('Album', credit)}" for credit in ["Artist", "Other artist", "Various Artists"]
    ]
    assert [group["file_ids"] for group in albums] == [["disc-one", "disc-two"], ["other"], ["compilation"]]
    assert [group["name"] for group in artists] == ["Artist", "Guest", "Other artist"]
    assert artists[1]["ref"] == f"artist:{artist_id('Guest')}"
    assert artists[1]["file_ids"] == ["disc-one"]
    for path, groups in [("albums", albums), ("artists", artists)]:
        for group in groups:
            ident = Ref.parse(group["ref"]).id
            detail = client.get(f"/api/library/{path}/{ident}").get_json()
            assert group["file_ids"] == detail["track_ids"]
            assert set(group["file_ids"]) <= {row["id"] for row in doc["files"]}


def test_sync_album_browse_matches_station_queries_and_refreshes_after_a_play(client, account):
    from dataclasses import replace

    tracks = [
        replace(_track("z", "First"), album="Zoo", artist="Alpha", year=1994, genre="ROCK", added_at="2024-01-01"),
        replace(_track("a", "Second"), album="Alfa", artist="Zulu", year=1994, genre="Rock", added_at="2025-01-01"),
        replace(_track("b", "Third"), album="Beta", artist="Beta", year=2000, genre="Jazz"),
        replace(_track("c", "Fourth"), album="Gamma"),
    ]
    with user_context(account):
        library = get_user_core(account).library
        library.metadata.tracks = tracks
        assert library._save_metadata()
        assert library.db.record_track_play("a", 100)
    before = client.get("/api/v1/sync").get_json()
    with user_context(account):
        assert library.db.record_track_play("z", 101)
        assert library.db.record_track_play("z", 102)

    refreshed = client.get(f"/api/v1/sync?cursor={before['cursor']}")
    assert refreshed.status_code == 200
    doc = refreshed.get_json()
    assert doc["album_genres"] == [genre["name"] for genre in client.get("/api/library/genres").get_json()["genres"]]
    albums = {album["name"]: album["album_browse"] for album in doc["albums"]}
    assert albums["Zoo"]["genre"] == "ROCK"
    assert albums["Alfa"]["year"] == 1994
    assert "year" not in albums["Gamma"]
    assert "frequent" not in albums["Beta"]

    def ranked(key, include=lambda metadata: True):
        matches = [(album["album_browse"][key], Ref.parse(album["ref"]).id)
                   for album in doc["albums"] if key in album["album_browse"] and include(album["album_browse"])]
        return [ident for _, ident in sorted(matches)]

    def station(query):
        return [album["id"] for album in client.get(f"/api/library/albums?{query}").get_json()["albums"]]

    assert ranked("newest") == station("sort=newest")
    assert ranked("frequent") == station("sort=frequent")
    assert ranked("by_year", lambda album: "year" in album) == station("sort=byYear")
    assert ranked("by_year", lambda album: album.get("year") == 1994) == station("sort=newest&year=1994")
    assert ranked("by_genre", lambda album: album.get("genre", "").lower() == "rock") == station("sort=frequent&genre=rock")
