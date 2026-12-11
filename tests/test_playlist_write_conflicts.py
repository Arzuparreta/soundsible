"""What happens to a playlist change when something else writes the library.

Every library write is a whole-library write: `replace_library` rewrites every
track, playlist and setting from one in-memory snapshot. That makes "which
snapshot was this applied to?" the only question that matters. Applied to a
stale one, an innocuous "add this song to that playlist" does not just risk
losing itself — it reverts whatever was committed in between, and the client is
told it all worked.

This is the failure these tests pin down: a song added to a playlist that never
appears, and playlist names that come back from weeks ago.
"""

import pytest

from player.library import LibraryManager
from shared.api import app as api_app
from shared.collection.user_cores import get_user_core, reset_user_cores
from shared.identity.hardening import _rate_limiter
from shared.collection.models import LibraryMetadata, Track
from shared.identity.multiuser_migration import ensure_multiuser_layout
from shared.identity.user_context import user_context


@pytest.fixture(autouse=True)
def _clear_rate_limits():
    _rate_limiter._events.clear()
    yield
    _rate_limiter._events.clear()


@pytest.fixture
def client():
    reset_user_cores()
    return api_app.test_client()


def _track(track_id: str) -> Track:
    return Track(
        id=track_id,
        title=f"Song {track_id}",
        artist="Extremoduro",
        album="Album",
        duration=255,
        file_hash=track_id,
        original_filename=f"{track_id}.m4a",
        file_size=10,
        bitrate=128,
        format="m4a",
    )


def _seed_library(user_id: str) -> None:
    """One account, two songs, and a playlist holding the first of them."""
    with user_context(user_id):
        library = get_user_core(user_id).library
        library.metadata = LibraryMetadata(
            version=1,
            tracks=[_track("tunnel"), _track("emparedado")],
            playlists={"Arma Reforger": ["tunnel"]},
            settings={},
        )
        assert library._save_metadata() is True


def _other_writer(user_id: str) -> LibraryManager:
    """A second manager over the same account — the other engine, the other tab.

    It loads the canonical library for itself, exactly like the process that
    has been running since before whatever the request is about to do.
    """
    with user_context(user_id):
        manager = LibraryManager(silent=True)
        manager.sync_library(silent=True)
        return manager


def test_adding_a_song_applies_to_the_library_as_it_is_now(client):
    """The reported bug: the song is added, and the playlist stays as it was.

    Somebody else renamed a playlist through a second writer. The request must
    build on that, not on the snapshot this process happened to be holding —
    otherwise the save that lands the song is the same save that undoes the
    rename, and the client is handed a library the engine will not serve.
    """
    user_id = ensure_multiuser_layout()["user_id"]
    _seed_library(user_id)
    # Warm the core's snapshot, then let another writer move the library on.
    with user_context(user_id):
        get_user_core(user_id).library.metadata.playlists  # noqa: B018 — loaded
    other = _other_writer(user_id)
    with user_context(user_id):
        assert other.metadata.rename_playlist("Arma Reforger", "Arma Reforger 2026") is True
        assert other._save_metadata() is True

    response = client.post(
        "/api/library/playlists/Arma%20Reforger%202026/tracks",
        json={"track_id": "emparedado"},
    )

    assert response.status_code == 200, response.get_json()
    playlists = response.get_json()["playlists"]
    assert playlists == {"Arma Reforger 2026": ["tunnel", "emparedado"]}
    # And the library the next sync fetches says the same thing. This is the
    # part the user sees: the song stays in the list instead of vanishing.
    assert client.get("/api/library").get_json()["playlists"] == playlists


def test_a_stale_writer_cannot_take_the_song_back_out(client):
    """The other half: a snapshot from before the add may not be committed.

    The write is refused rather than applied, so the playlist keeps the song
    and the stale writer is told its change did not land.
    """
    user_id = ensure_multiuser_layout()["user_id"]
    _seed_library(user_id)
    stale = _other_writer(user_id)

    response = client.post(
        "/api/library/playlists/Arma%20Reforger/tracks",
        json={"track_id": "emparedado"},
    )
    assert response.status_code == 200, response.get_json()

    with user_context(user_id):
        stale.metadata.create_playlist("Halo")
        assert stale._save_metadata() is False

    assert client.get("/api/library").get_json()["playlists"] == {
        "Arma Reforger": ["tunnel", "emparedado"]
    }


def test_playlist_admission_owns_the_song_and_membership_in_one_commit(client):
    user_id = ensure_multiuser_layout()["user_id"]
    _seed_library(user_id)
    entry = {"keys": ["yt:7N3rFdE3u3Y"], "title": "Autorretrato", "artist": "Extremoduro"}
    response = client.post("/api/library/playlists/Arma%20Reforger/tracks", json={"entry": entry})
    assert response.status_code == 200, response.get_json()
    snapshot = response.get_json()
    item_id = snapshot['playlists']['Arma Reforger'][-1]
    assert item_id != '7N3rFdE3u3Y'
    assert any(row['item_id'] == item_id for row in snapshot['saved'])
    assert next(row for row in snapshot['items'] if row['item_id'] == item_id)['title'] == 'Autorretrato'
    assert client.get('/api/library/collection').get_json()['playlists'] == snapshot['playlists']
    # A second manager/session sees the same item; retries never duplicate it.
    reset_user_cores()
    repeated = client.post("/api/library/playlists/Arma%20Reforger/tracks", json={"entry": entry})
    assert repeated.get_json()['playlists'] == snapshot['playlists']


def test_playlist_admission_rolls_back_its_saved_properties_on_persistence_failure(client, monkeypatch):
    user_id = ensure_multiuser_layout()["user_id"]
    _seed_library(user_id)
    with user_context(user_id):
        db = get_user_core(user_id).library.db
    from shared.collection import library_changes
    monkeypatch.setattr(library_changes, 'sync_source', lambda *args: (_ for _ in ()).throw(RuntimeError('disk failed')))
    response = client.post("/api/library/playlists/Arma%20Reforger/tracks", json={"entry": {
        "keys": ["yt:7N3rFdE3u3Y"], "title": "Autorretrato",
    }})
    assert response.status_code == 503
    from shared.collection.items import Collection
    snapshot = Collection(db).snapshot()
    assert snapshot['saved'] == []
    assert snapshot['playlists'] == {'Arma Reforger': ['tunnel']}


def test_collection_validator_changes_for_marks_and_sources_and_avoids_unchanged_body(client):
    user_id = ensure_multiuser_layout()["user_id"]
    _seed_library(user_id)
    response = client.get('/api/library/collection')
    assert response.status_code == 200
    token = response.headers['ETag']
    assert client.get('/api/library/collection', headers={'If-None-Match': token}).status_code == 304
    # The public mark operation updates the same collection resource, without
    # requiring a different file-library revision or another client-side join.
    assert client.put('/api/library/favourites', json={'entry': {'keys': ['lib:tunnel']}, 'marked': True}).status_code == 200
    marked = client.get('/api/library/collection', headers={'If-None-Match': token})
    assert marked.status_code == 200
    assert marked.headers['ETag'] != token
    assert marked.get_json()['saved'][0]['favourite']
    assert marked.get_json()['files'][0]['item_id'] == 'tunnel'


def test_a_refused_playlist_write_is_reported_as_a_conflict(client, monkeypatch):
    """A save that did not happen must not answer with the map it would have
    written. Echoing it back is what makes the change look applied until the
    next sync silently takes it away again."""
    user_id = ensure_multiuser_layout()["user_id"]
    _seed_library(user_id)

    with user_context(user_id):
        library = get_user_core(user_id).library
    monkeypatch.setattr(library, "_save_metadata", lambda **kwargs: False)
    library.last_save_error = "library_conflict"

    response = client.post(
        "/api/library/playlists/Arma%20Reforger/tracks",
        json={"track_id": "emparedado"},
    )

    assert response.status_code == 409
    assert response.get_json()["code"] == "library_conflict"
    assert library.metadata.playlists["Arma Reforger"] == ["tunnel"]


def _run_in_thread(fn):
    import threading

    result = []
    errors = []

    def target():
        try:
            result.append(fn())
        except BaseException as exc:
            errors.append(exc)

    worker = threading.Thread(target=target)
    worker.start()
    worker.join(timeout=10)
    assert not worker.is_alive(), "concurrent test request timed out"
    if errors:
        raise errors[0]
    return result[0]


@pytest.mark.parametrize(('path', 'body'), [
    ('/api/library/playlists', {'name': 'Pending'}),
    ('/api/migration/import-playlist', {'name': 'Pending', 'track_ids': ['tunnel']}),
])
def test_fresh_and_conditional_reads_agree_while_a_playlist_is_pending(client, monkeypatch, path, body):
    user_id = ensure_multiuser_layout()['user_id']
    _seed_library(user_id)
    first = client.get('/api/library')
    old_playlists = first.get_json()['playlists']
    headers = {'If-None-Match': first.headers['ETag']}
    with user_context(user_id):
        lib = get_user_core(user_id).library
    original = lib.db.replace_library
    observed = []

    def while_committing(metadata, **options):
        assert 'Pending' in metadata.playlists

        def read_concurrently():
            concurrent = client.application.test_client()
            fresh = concurrent.get('/api/library')
            assert fresh.get_json()['playlists'] == old_playlists
            assert concurrent.get('/api/library', headers=headers).status_code == 304

        _run_in_thread(read_concurrently)
        observed.append(True)
        return original(metadata, **options)

    monkeypatch.setattr(lib.db, 'replace_library', while_committing)
    assert client.post(path, json=body).status_code == 200
    assert observed == [True]
    response = client.get('/api/library', headers=headers)
    assert response.status_code == 200 and 'Pending' in response.get_json()['playlists']


def test_fresh_and_conditional_reads_agree_during_a_missing_track_purge(client, monkeypatch):
    from player import library

    user_id = ensure_multiuser_layout()['user_id']
    _seed_library(user_id)
    first = client.get('/api/library')
    before = first.get_json()
    headers = {'If-None-Match': first.headers['ETag']}
    checked = []

    def check_file(track):
        checked.append(track.id)
        if len(checked) == 2:
            def read_concurrently():
                concurrent = client.application.test_client()
                assert concurrent.get('/api/library').get_json() == before
                assert concurrent.get('/api/library', headers=headers).status_code == 304

            _run_in_thread(read_concurrently)
        return None

    monkeypatch.setattr(library, 'resolve_local_track_path', check_file)
    response = client.post('/api/library/purge-missing')
    assert response.status_code == 200
    assert response.get_json()['removed'] == len(checked) == 2
    fresh = client.get('/api/library', headers=headers)
    assert fresh.status_code == 200 and fresh.get_json()['tracks'] == []


def test_subscribing_preserves_the_playlist_saved_during_its_feed_fetch(client, monkeypatch):
    from shared.main.podcasts import subscriptions as podcast_subscriptions
    from shared.main.podcasts.rss import FeedCheck, FeedPage

    user_id = ensure_multiuser_layout()['user_id']
    _seed_library(user_id)
    with user_context(user_id):
        lib = get_user_core(user_id).library
    original = lib.db.replace_library
    compared = []

    def before_commit(metadata, **options):
        if metadata.podcast_subscriptions:
            def read_concurrently():
                concurrent = client.application.test_client()
                fresh = concurrent.get('/api/library')
                assert fresh.get_json()['podcast_subscriptions'] == []
                assert concurrent.get('/api/library', headers={'If-None-Match': fresh.headers['ETag']}).status_code == 304

            _run_in_thread(read_concurrently)
            compared.append(True)
        return original(metadata, **options)

    def fetch(_):
        def create_concurrently():
            concurrent = client.application.test_client()
            assert concurrent.post('/api/library/playlists', json={'name': 'During fetch'}).status_code == 200

        _run_in_thread(create_concurrently)
        feed = b'<rss version="2.0"><channel><title>Fixture show</title></channel></rss>'
        return FeedCheck(FeedPage(feed, None), {})

    monkeypatch.setattr(lib.db, 'replace_library', before_commit)
    monkeypatch.setattr(podcast_subscriptions, 'assert_safe_http_url', lambda _: None)
    monkeypatch.setattr(podcast_subscriptions, 'check_feed', fetch)
    response = client.post('/api/podcasts/subscribe', json={'rss_url': 'https://example.test/feed'})
    assert response.status_code == 200
    sub = response.get_json()['subscription']
    saved = lib.db.load_library_metadata()
    assert 'During fetch' in saved.playlists
    assert saved.podcast_subscriptions == [sub]
    assert sub['id'] in saved.podcast_episode_cache
    assert client.get('/api/library').get_json()['podcast_subscriptions'] == [sub]
    assert compared == [True]


def test_captured_track_edit_rejects_a_newer_membership_without_losing_it(client):
    user_id = ensure_multiuser_layout()["user_id"]
    _seed_library(user_id)
    assert client.post("/api/library/playlists/Arma%20Reforger/tracks", json={"track_id": "emparedado"}).status_code == 200
    stale = {"expected_track_ids": ["tunnel"], "track_ids": []}
    assert client.patch("/api/library/playlists/Arma%20Reforger", json=stale).status_code == 409
    assert client.delete("/api/library/playlists/Arma%20Reforger", json=stale).status_code == 409
    assert client.get("/api/library").get_json()["playlists"]["Arma Reforger"] == ["tunnel", "emparedado"]


def test_reorder_cannot_drop_a_new_playlist_and_explicit_order_survives_json(client):
    user_id = ensure_multiuser_layout()["user_id"]
    _seed_library(user_id)
    assert client.post("/api/library/playlists", json={"name": "Second"}).status_code == 200
    assert client.patch("/api/library/playlists", json={"expected_order": ["Arma Reforger"], "order": ["Arma Reforger"]}).status_code == 409
    assert client.patch("/api/library/playlists", json={"expected_order": ["Arma Reforger", "Second"], "order": ["Second"]}).status_code == 400
    response = client.patch("/api/library/playlists", json={"expected_order": ["Arma Reforger", "Second"], "order": ["Second", "Arma Reforger"]})
    assert response.status_code == 200
    assert response.get_json()["settings"]["playlist_order"] == ["Second", "Arma Reforger"]
    assert client.patch("/api/library/playlists/Second", json={"name": "Renamed", "expected_track_ids": []}).status_code == 200
    assert client.get("/api/library").get_json()["settings"]["playlist_order"] == ["Renamed", "Arma Reforger"]
    assert client.delete("/api/library/playlists/Renamed", json={"expected_track_ids": []}).status_code == 200
    assert client.get("/api/library").get_json()["settings"]["playlist_order"] == ["Arma Reforger"]


def test_invalid_combined_edit_does_not_partly_rename_shared_metadata(client):
    user_id = ensure_multiuser_layout()["user_id"]
    _seed_library(user_id)
    response = client.patch("/api/library/playlists/Arma%20Reforger", json={"name": "Incorrect", "track_ids": "bad"})
    assert response.status_code == 400
    assert client.get("/api/library").get_json()["playlists"] == {"Arma Reforger": ["tunnel"]}


def test_combined_edit_validates_the_cover_against_the_new_track_list(client):
    user_id = ensure_multiuser_layout()["user_id"]
    _seed_library(user_id)
    path = "/api/library/playlist-edits/Arma%20Reforger"
    edit = {"expected_track_ids": ["tunnel"], "name": " Renamed ", "track_ids": ["emparedado"]}

    rejected = client.patch(path, json={**edit, "cover_track_id": "tunnel"})
    assert rejected.status_code == 400
    assert rejected.get_json()["error"] == "Invalid cover_track_id (not in playlist)"
    assert client.get("/api/library").get_json()["playlists"] == {"Arma Reforger": ["tunnel"]}

    accepted = client.patch(path, json={**edit, "cover_track_id": " emparedado "})
    assert accepted.status_code == 200
    assert accepted.get_json()["playlists"] == {"Renamed": ["emparedado"]}
    assert accepted.get_json()["settings"]["playlist_covers"] == {"Renamed": "emparedado"}

    cleared = client.patch("/api/library/playlist-edits/Renamed", json={
        "expected_track_ids": ["emparedado"], "cover_track_id": " ",
    })
    assert cleared.status_code == 200
    assert not cleared.get_json()["settings"].get("playlist_covers")


def test_new_edit_routes_require_preconditions_and_do_not_mutate_without_them(client):
    user_id = ensure_multiuser_layout()["user_id"]
    _seed_library(user_id)
    assert client.patch("/api/library/playlist-edits", json={"order": []}).status_code == 400
    assert client.patch("/api/library/playlist-edits/Arma%20Reforger", json={"name": "Unsafe"}).status_code == 400
    assert client.delete("/api/library/playlist-edits/Arma%20Reforger").status_code == 400
    assert client.get("/api/library").get_json()["playlists"] == {"Arma Reforger": ["tunnel"]}
    reply = client.patch("/api/library/playlist-edits/Arma%20Reforger", json={"expected_track_ids": ["tunnel"], "track_ids": []})
    assert reply.status_code == 200
    assert reply.get_json()["playlists"]["Arma Reforger"] == []


def test_legacy_preview_addition_uses_the_same_item_after_its_file_is_removed(client):
    user_id = ensure_multiuser_layout()['user_id']
    _seed_library(user_id)
    video = 'B1111111111'
    with user_context(user_id):
        core = get_user_core(user_id)
        core.favourites.toggle_saved({'keys': [f'yt:{video}'], 'title': 'Saved song', 'artist': 'Artist'})
        item_id = core.favourites.get_entries()[0]['item_id']
        track = _track('downloaded-source')
        track.youtube_id = video
        core.library.metadata.add_track(track)
        core.library.require_saved()
        core.library.metadata.remove_track(track.id)
        core.library.require_saved()
    response = client.post('/api/library/playlists/Arma%20Reforger/tracks', json={'track_id': video})
    assert response.status_code == 200
    assert response.get_json()['playlists']['Arma Reforger'] == ['tunnel', item_id]
    snapshot = client.get('/api/library/collection').get_json()
    assert snapshot['playlists']['Arma Reforger'] == ['tunnel', item_id]
    song = next(row for row in snapshot['items'] if row['item_id'] == item_id)
    assert song['id'] == video
    assert song['title'] == track.title  # the private source labels survive removal


def test_acquisition_publishes_only_after_source_and_item_identity_commit(client, monkeypatch):
    from shared.acquisition.library_intake import add_tracks_to_user_library
    user_id = ensure_multiuser_layout()['user_id']
    _seed_library(user_id)
    with user_context(user_id):
        lib = get_user_core(user_id).library
        original = lib.db.replace_library
        observed = []

        def while_committing(metadata, **options):
            public = client.get('/api/library').get_json()['tracks']
            canonical = client.get('/api/library/collection').get_json()['files']
            observed.append(([row['id'] for row in public], [row['id'] for row in canonical]))
            assert 'pending-source' not in observed[-1][0]
            assert observed[-1][0] == observed[-1][1]
            return original(metadata, **options)

        monkeypatch.setattr(lib.db, 'replace_library', while_committing)
        assert add_tracks_to_user_library([_track('pending-source')], user_id=user_id) == 1
    assert observed
    public = client.get('/api/library').get_json()['tracks']
    acquired = next(row for row in public if row['id'] == 'pending-source')
    assert acquired['item_id']
    canonical = client.get('/api/library/collection').get_json()['files']
    assert next(row for row in canonical if row['id'] == acquired['id'])['item_id'] == acquired['item_id']
