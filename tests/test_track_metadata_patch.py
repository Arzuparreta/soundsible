"""Explicit edits retain canonical references and existing read projections."""
from copy import deepcopy
from pathlib import Path

import pytest

from player.library import LibraryManager
from shared.collection.library_fingerprint import fingerprint
from shared.collection.library_lifecycle import LibraryPersistenceError
from scripts.benchmark_library_export import library
from shared.acquisition import download_pump
from shared.collection import library_tasks
from shared.presence import realtime


@pytest.fixture
def manager(monkeypatch):
    target = LibraryManager(silent=True)
    target.metadata = library(12)
    target.metadata.playlists = {'Mix': [t.id for t in target.metadata.tracks[:3]]}
    monkeypatch.setattr(target, '_export_committed', lambda: None)
    assert target._save_metadata()
    return target


@pytest.mark.parametrize('changes', [
    {'title': 'Edited'}, {'artist': 'New artist', 'album': 'New album', 'album_artist': 'Album artist'},
    {'metadata_modified_by_user': True, 'cover_source': 'manual'},
])
def test_edit_matches_full_writer_without_staging_unrelated_rows(manager, changes, tmp_path, monkeypatch):
    from shared.database import DatabaseManager
    expected = deepcopy(manager.metadata)
    for name, value in changes.items():
        setattr(expected.tracks[0], name, value)
    reference = DatabaseManager(str(tmp_path / 'reference.db'))
    reference.replace_library(deepcopy(manager.metadata))
    reference.replace_library(expected)
    track_id = manager.metadata.tracks[0].id
    monkeypatch.setattr(manager.db, 'replace_library', lambda *a, **k: pytest.fail('whole-library write'))
    previous = manager._library_revision
    assert manager.patch_track_metadata(track_id, changes)
    assert manager._library_revision == previous + 1
    actual = manager.db.load_library_metadata()
    expected_stored = reference.load_library_metadata()
    # Dates are claimed independently in the two fixture databases.
    for a, b in zip(actual.tracks, expected_stored.tracks):
        b.added_at = a.added_at
    assert actual.to_public_dict() == expected_stored.to_public_dict()
    assert manager.db.public_source()['fingerprint'] == fingerprint(manager.metadata)
    with manager.db._get_connection() as conn:
        assert conn.execute('SELECT valid FROM library_search_state').fetchone()[0] == 1


def test_failed_edit_never_leaks_into_live_model(manager, monkeypatch):
    before = deepcopy(manager.metadata)
    def failed(*args, **kwargs):
        raise OSError('disk full')
    monkeypatch.setattr(manager.db, 'patch_track_metadata', failed)
    with pytest.raises(LibraryPersistenceError):
        manager.patch_track_metadata(before.tracks[0].id, {'title': 'Must not appear'})
    assert manager.metadata.tracks[0].title == before.tracks[0].title
    assert manager.db.load_library_metadata().tracks[0].title == before.tracks[0].title


@pytest.mark.parametrize('reloaded', [False, True])
def test_undeclared_unsaved_changes_are_not_committed(manager, reloaded):
    if reloaded:
        manager.metadata.tracks[0].artists = None
        assert manager._save_metadata()
        manager._reload_canonical()
    manager.metadata.tracks[1].title = 'Unrelated dirty edit'
    with pytest.raises(LibraryPersistenceError):
        manager.patch_track_metadata(manager.metadata.tracks[0].id, {'title': 'Declared'})
    assert manager.db.load_library_metadata().tracks[1].title != 'Unrelated dirty edit'


@pytest.mark.parametrize('dirty', ['same_field', 'other_field', 'header', 'order'])
def test_incremental_proof_rejects_every_dirty_source(manager, dirty):
    track_id = manager.metadata.tracks[0].id
    if dirty == 'same_field':
        manager.metadata.tracks[0].title = 'Unsaved title'
    elif dirty == 'other_field':
        manager.metadata.tracks[0].artists.append('Unsaved artist')
    elif dirty == 'header':
        manager.metadata.settings['dirty'] = ['Unsaved']
    else:
        manager.metadata.tracks.reverse()
    previous = manager._library_revision
    with pytest.raises(LibraryPersistenceError):
        manager.patch_track_metadata(track_id, {'title': 'Declared title'})
    assert manager.db.get_library_revision() == previous


def test_direct_patch_refuses_unrequested_candidate_edits(manager):
    before = fingerprint(manager.metadata)
    candidate = deepcopy(manager.metadata)
    track = candidate.tracks[0]
    track.title = 'Declared'
    track.duration += 1
    with pytest.raises(ValueError, match='unchanged canonical source'):
        manager.db.patch_track_metadata(track.id, {'title': 'Declared'},
                                       expected_revision=manager._library_revision,
                                       previous_fingerprint=before, metadata=candidate)
    assert fingerprint(manager.db.load_library_metadata()) == before


def test_incremental_edit_does_not_select_unrelated_proof_rows(manager, monkeypatch):
    from contextlib import contextmanager
    original = manager.db._get_connection
    statements = []

    @contextmanager
    def traced():
        with original() as conn:
            conn.set_trace_callback(statements.append)
            try:
                yield conn
            finally:
                conn.set_trace_callback(None)

    monkeypatch.setattr(manager.db, '_get_connection', traced)
    assert manager.patch_track_metadata(manager.metadata.tracks[0].id, {'title': 'Directed'})
    assert not any('SELECT lt.track_id,lt.position,p.hash' in query for query in statements)
    assert manager.db.public_source()['fingerprint'] == fingerprint(manager.metadata)


def test_incremental_edit_repairs_nullable_changed_row_proof(manager):
    track = manager.metadata.tracks[0]
    with manager.db._get_connection() as conn:
        conn.execute('UPDATE library_public_rows SET hash=NULL,identity=NULL WHERE id=?', (track.id,))
    assert manager.patch_track_metadata(track.id, {'title': track.title})
    with manager.db._get_connection() as conn:
        row = conn.execute('SELECT hash,identity FROM library_public_rows WHERE id=?', (track.id,)).fetchone()
    assert row[0] is not None and row[1] == track.file_hash


def test_unknown_fields_and_missing_track_are_refused(manager):
    with pytest.raises(ValueError):
        manager.patch_track_metadata(manager.metadata.tracks[0].id, {'id': 'replacement'})
    assert not manager.patch_track_metadata('missing', {'title': 'No song'})


def test_edit_after_new_manager_load(manager, monkeypatch):
    other = LibraryManager(silent=True)
    other._reload_canonical()
    monkeypatch.setattr(other, '_export_committed', lambda: None)
    assert other.patch_track_metadata(other.metadata.tracks[0].id, {'title': 'After restart'})


@pytest.mark.parametrize('legacy', [{'artists': None}, {'duration': 120.0}])
def test_edit_repairs_proof_when_reloaded_legacy_values_are_normalized(manager, legacy):
    track = manager.metadata.tracks[0]
    for name, value in legacy.items():
        setattr(track, name, value)
    assert manager._save_metadata()
    manager._reload_canonical()
    assert manager.db.public_source()['fingerprint'] != fingerprint(manager.metadata)
    assert manager.patch_track_metadata(track.id, {'title': 'After normalization'})
    stored = manager.db.load_library_metadata()
    assert stored.get_track_by_id(track.id).title == 'After normalization'
    flat, _ = manager.db.load_library_snapshot(project_artists=False)
    assert manager.db.public_source()['fingerprint'] == fingerprint(flat)


def test_legacy_artist_edit_updates_only_the_declared_track(manager, monkeypatch):
    from shared.sqlite_changes import Cursor, changes_since

    for track in manager.metadata.tracks:
        track.artists = None
    track_id = manager.metadata.tracks[0].id
    assert manager._save_metadata()
    manager._reload_canonical()
    assert manager.metadata.tracks[0].artists == ['Artist 0']
    previous = Cursor.parse(manager.db.public_source()['cursor'])
    monkeypatch.setattr(manager.db, 'replace_library', lambda *a, **k: pytest.fail('whole-library write'))

    assert manager.patch_track_metadata(track_id, {'artist': 'New artist'})
    assert manager.metadata.get_track_by_id(track_id).artists == ['New artist']
    assert manager.metadata.tracks[1].artists == ['Artist 0']
    current = Cursor.parse(manager.db.public_source()['cursor'])
    with manager.db._get_connection() as conn:
        assert conn.execute('SELECT COUNT(*) FROM tracks WHERE artists_json IS NOT NULL').fetchone()[0] == 0
        assert changes_since(conn, previous, current) == [('track', track_id, 'UPDATE')]


def test_external_sql_invalidates_proof_and_uses_canonical_fallback(manager):
    track_id = manager.metadata.tracks[0].id
    other_id = manager.metadata.tracks[1].id
    with manager.db._get_connection() as conn:
        conn.execute('UPDATE tracks SET title=? WHERE id=?', ('External change', other_id))
    assert manager.db.public_source() is None
    assert manager.patch_track_metadata(track_id, {'title': 'Declared change'})
    stored = manager.db.load_library_metadata()
    assert stored.tracks[0].title == 'Declared change'
    assert stored.tracks[1].title == 'External change'
    assert manager.db.public_source() is not None


def test_projection_failure_rolls_back_track_and_revision(manager, monkeypatch):
    before = manager._library_revision
    title = manager.metadata.tracks[0].title
    def fail(*args, **kwargs):
        raise OSError('projection failed')
    monkeypatch.setattr('shared.collection.library_search.sync', fail)
    with pytest.raises(LibraryPersistenceError):
        manager.patch_track_metadata(manager.metadata.tracks[0].id, {'title': 'Never committed'})
    assert manager.db.get_library_revision() == before
    assert manager.db.load_library_metadata().tracks[0].title == title


@pytest.mark.parametrize('format_name', ['mp3', 'flac', 'ogg', 'opus', 'm4a', 'mp4', 'wav'])
def test_stable_label_routes_never_rewrite_audio_or_membership(manager, tmp_path, monkeypatch, format_name):
    import inspect
    import io
    from flask import Flask
    from PIL import Image
    import shared.api as api
    from shared.main.routes import library as routes
    from shared.media.artwork import ArtworkStore

    track = manager.metadata.tracks[0]
    track.format = format_name
    track.album_artist = 'Original artist'
    assert manager._save_metadata()
    ids = [row.id for row in manager.metadata.tracks]
    membership = deepcopy(manager.metadata.playlists)
    artwork = ArtworkStore(tmp_path / 'artwork', tmp_path / 'variants')
    monkeypatch.setattr('shared.media.artwork.artwork_store', lambda: artwork)
    monkeypatch.setattr("shared.acquisition.download_pump.mirror_track_into_pool", lambda *a, **k: None)
    monkeypatch.setattr("shared.presence.realtime.emit_to_user", lambda *a, **k: None)
    monkeypatch.setattr(routes, '_get_api', lambda: {
        'get_library': lambda: manager,
        'get_track_by_id': lambda lib, key: lib.metadata.get_track_by_id(key),
        'mark_track_metadata_updated': library_tasks.mark_track_metadata_updated,
        'emit_to_user': realtime.emit_to_user,
    })
    app = Flask(__name__)
    with app.test_request_context(json={'title': 'Stable title', 'album_artist': None}):
        reply = inspect.unwrap(routes.update_track_labels)(track.id)
    assert reply.json == {'status': 'success', 'storage': 'library', 'id': track.id}
    assert manager.db.load_library_metadata().get_track_by_id(track.id).title == 'Stable title'
    assert manager.db.load_library_metadata().get_track_by_id(track.id).album_artist is None
    image = io.BytesIO()
    Image.new('RGB', (16, 16), 'green').save(image, 'PNG')
    with app.test_request_context(method='POST', data={'file': (io.BytesIO(image.getvalue()), 'cover.png')}):
        reply = inspect.unwrap(routes.upload_track_label_cover)(track.id)
    assert reply.json['storage'] == 'library'
    assert Path(artwork.effective_path(track.id)).read_bytes() == image.getvalue()
    with app.test_request_context(method='POST'):
        reply = inspect.unwrap(routes.clear_track_label_cover)(track.id)
    assert reply.json['storage'] == 'library'
    assert artwork.effective_path(track.id) is None
    assert [row.id for row in manager.metadata.tracks] == ids
    assert manager.metadata.playlists == membership
    assert manager.db.load_library_metadata().get_track_by_id(track.id).format == format_name


@pytest.mark.parametrize('body', [None, [], {}, {'title': None}, {'title': 1}, {'cover_url': 'https://example.com'}, {'title': 'x' * 4097}, {'album_artist': []}])
def test_stable_label_edit_rejects_invalid_payload_without_mutation(manager, monkeypatch, body):
    import inspect
    from flask import Flask
    from shared.main.routes import library as routes
    before = manager.db.load_library_metadata().tracks[0].title
    monkeypatch.setattr(routes, '_get_api', lambda: {
        'get_library': lambda: manager,
        'get_track_by_id': lambda lib, key: lib.metadata.get_track_by_id(key),
    })
    with Flask(__name__).test_request_context(json=body):
        reply, status = inspect.unwrap(routes.update_track_labels)(manager.metadata.tracks[0].id)
    assert status == 400
    assert manager.db.load_library_metadata().tracks[0].title == before


@pytest.mark.parametrize('fail_save', [False, True])
def test_stable_cover_rejects_bad_image_or_failed_commit_before_publication(manager, tmp_path, monkeypatch, fail_save):
    import inspect
    import io
    from flask import Flask
    from PIL import Image
    from shared.main.routes import library as routes
    from shared.media.artwork import ArtworkStore
    artwork = ArtworkStore(tmp_path / 'artwork', tmp_path / 'variants')
    image = io.BytesIO()
    Image.new('RGB', (16, 16), 'red').save(image, 'PNG')
    track = manager.metadata.tracks[0]
    artwork.bind(track.id, artwork.put(image.getvalue()), 'manual')
    before = artwork.ref(track.id)
    monkeypatch.setattr('shared.media.artwork.artwork_store', lambda: artwork)
    def reject(*args, **kwargs):
        raise LibraryPersistenceError('library_storage_unavailable')
    monkeypatch.setattr(routes, '_get_api', lambda: {
        'get_library': lambda: manager,
        'get_track_by_id': lambda lib, key: lib.metadata.get_track_by_id(key),
        'mark_track_metadata_updated': reject,
    })
    if fail_save:
        image = io.BytesIO()
        Image.new('RGB', (16, 16), 'green').save(image, 'PNG')
        data = image.getvalue()
    else:
        data = b'not an image'
    with Flask(__name__).test_request_context(method='POST', data={'file': (io.BytesIO(data), 'cover.png')}):
        if fail_save:
            with pytest.raises(LibraryPersistenceError):
                inspect.unwrap(routes.upload_track_label_cover)(track.id)
        else:
            reply, status = inspect.unwrap(routes.upload_track_label_cover)(track.id)
            assert status == 400
    assert artwork.ref(track.id) == before


@pytest.mark.parametrize('shared_pool', [False, True])
def test_labels_reach_the_pool_catalog_only_while_one_account_owns_it(monkeypatch, shared_pool):
    from types import SimpleNamespace
    import shared.api as api
    from shared.collection.models import LibraryMetadata

    pool = library(2)
    edited = deepcopy(pool.tracks[0])
    edited.title = 'A member label'
    monkeypatch.setattr('shared.identity.users.instance_has_multiple_users', lambda: shared_pool)
    monkeypatch.setattr("shared.acquisition.download_pump.get_downloader", lambda **_: SimpleNamespace(library=LibraryMetadata(1, pool.tracks, {}, {})))

    download_pump.mirror_track_into_pool(edited)

    assert (pool.tracks[0].title == 'A member label') is not shared_pool


def test_edit_gives_an_upgraded_database_its_header_hash(manager):
    with manager.db._get_connection() as conn:
        conn.execute('DELETE FROM library_public_headers')  # As before the upgrade.
        conn.commit()
    assert manager.db.public_source()['headers'] is None
    manager.patch_track_metadata(manager.metadata.tracks[0].id, {'title': 'Edited'})
    assert manager.db.public_source()['headers'] is not None


def test_edit_succeeds_when_manager_metadata_is_unloaded(manager, monkeypatch):
    fresh = LibraryManager(silent=True)
    monkeypatch.setattr(fresh, '_export_committed', lambda: None)
    assert fresh.metadata is None
    assert fresh._library_revision == fresh.db.get_library_revision()
    track_id = manager.metadata.tracks[0].id
    assert fresh.patch_track_metadata(track_id, {'title': 'Edited from unloaded'})
    assert fresh.metadata is not None
    assert fresh.metadata.get_track_by_id(track_id).title == 'Edited from unloaded'
    assert fresh.db.load_library_metadata().get_track_by_id(track_id).title == 'Edited from unloaded'


def test_legacy_artist_edit_avoids_redundant_full_reloads(manager, monkeypatch):
    for track in manager.metadata.tracks:
        track.artists = None
    track_id = manager.metadata.tracks[0].id
    assert manager._save_metadata()
    manager._reload_canonical()
    monkeypatch.setattr(manager.db, 'load_library_metadata', lambda *a, **k: pytest.fail('redundant projected reload'))
    monkeypatch.setattr(manager, '_reload_canonical', lambda *a, **k: pytest.fail('redundant post-commit reload'))
    assert manager.patch_track_metadata(track_id, {'title': 'Single load edit'})
    assert manager.metadata.get_track_by_id(track_id).title == 'Single load edit'


@pytest.mark.parametrize('edit', [{'artist': 'Bob'}, {'album_artist': 'Alice'}])
def test_catalog_display_change_keeps_live_model_aligned_for_subsequent_edits(manager, edit):
    t0, t1 = manager.metadata.tracks[:2]
    if 'artist' in edit:
        t0.artist, t0.artists = 'Alice', None
        t1.artist, t1.artists = 'alice', None
    else:
        t0.artist, t0.album_artist, t0.artists = 'alice', None, None
    assert manager._save_metadata()
    manager._reload_canonical()
    assert manager.patch_track_metadata(t0.id, edit)
    # A subsequent non-catalog edit must see the updated catalog display names.
    assert manager.patch_track_metadata(t0.id, {'title': 'Second edit succeeds'})
    stored = manager.db.load_library_metadata()
    assert stored.get_track_by_id(t0.id).title == 'Second edit succeeds'
    assert [t.artists for t in manager.metadata.tracks[:2]] == [t.artists for t in stored.tracks[:2]]


def test_artist_names_by_track_chunks_large_batches(tmp_path):
    from shared.database import DatabaseManager

    db = DatabaseManager(str(tmp_path / 'chunked.db'))
    meta = library(1100)
    db.replace_library(meta)
    with db._get_connection() as conn:
        credits = db._artist_names_by_track(conn, [track.id for track in meta.tracks])
    assert len(credits) == 1100
