"""Canonical public-source verification and journals for partial HTTP deltas."""
from shared.sqlite_changes import install_changes, cursor, changes_since, MAX_KEYS


INVALIDATING_TABLES = ('tracks', 'library_tracks', 'library_state', 'playlists',
                       'playlist_tracks', 'track_id_aliases', 'artists', 'albums', 'track_artists', 'collection_files')
CATALOG_JOURNAL = 'library_credit_changes'


def install(conn):
    conn.execute('CREATE TABLE IF NOT EXISTS library_public_source ('
                 'singleton INTEGER PRIMARY KEY CHECK(singleton=1),valid INTEGER, fingerprint TEXT,ordering INTEGER,ordering_dirty INTEGER DEFAULT 1)')
    conn.execute("INSERT OR IGNORE INTO library_public_source VALUES (1,0,'',0,1)")
    conn.execute('CREATE TABLE IF NOT EXISTS library_public_order ('
                 'singleton INTEGER PRIMARY KEY CHECK(singleton=1),token TEXT NOT NULL)')
    conn.execute('INSERT OR IGNORE INTO library_public_order VALUES (1,lower(hex(randomblob(16))))')
    conn.execute('''
        CREATE TRIGGER IF NOT EXISTS library_public_order_changed
        AFTER UPDATE OF ordering ON library_public_source WHEN NEW.ordering IS NOT OLD.ordering BEGIN
            UPDATE library_public_order SET token=lower(hex(randomblob(16))) WHERE singleton=1;
        END
    ''')
    # The header hash of the source with that fingerprint. Its own table, so
    # an older engine opening this database never sees an unexpected column;
    # one that saves leaves a stale fingerprint here. The reader can still
    # verify headers against a served base of the same canonical fingerprint.
    conn.execute('CREATE TABLE IF NOT EXISTS library_public_headers ('
                 'singleton INTEGER PRIMARY KEY CHECK(singleton=1),fingerprint TEXT,hash TEXT)')
    conn.execute('CREATE TABLE IF NOT EXISTS library_public_rows (id TEXT PRIMARY KEY,hash BLOB,identity TEXT)')
    conn.execute('CREATE INDEX IF NOT EXISTS library_public_identity ON library_public_rows(identity)')
    install_changes(conn, (('library_public_rows', 'track', 'id'),))
    # Older engines read the original journal as exclusively track events.
    install_changes(conn, (('track_artists', 'credit', 'track_id'), ('artists', 'artist', 'id')),
                    journal=CATALOG_JOURNAL)
    for table in INVALIDATING_TABLES:
        for operation in ('INSERT', 'UPDATE', 'DELETE'):
            mutation = ('UPDATE library_public_source SET valid=0,ordering_dirty=1 '
                        'WHERE singleton=1 AND (valid=1 OR ordering_dirty=0);'
                        if table == 'library_tracks' else
                        'UPDATE library_public_source SET valid=0 WHERE singleton=1 AND valid=1;')
            conn.execute(f'CREATE TRIGGER IF NOT EXISTS invalidate_public_{table}_{operation} '
                         f'AFTER {operation} ON {table} BEGIN {mutation} END')


def sync_source(conn, metadata, order_changed, headers, fingerprint):
    """Publish the proof computed while storing the track rows."""
    from shared.collection.library_fingerprint import header_digest
    from shared.collection.models import LibraryMetadata

    conn.execute('DELETE FROM library_public_rows WHERE id NOT IN (SELECT track_id FROM library_tracks)')
    if type(metadata) is not LibraryMetadata or fingerprint is None:
        conn.execute('UPDATE library_public_source SET valid=0 WHERE singleton=1')
        return
    conn.execute('UPDATE library_public_source SET valid=1,fingerprint=?,'
                 'ordering=ordering+MAX(ordering_dirty,?),ordering_dirty=0 WHERE singleton=1',
                 (fingerprint, int(order_changed)))
    conn.execute('INSERT OR REPLACE INTO library_public_headers VALUES (1,?,?)',
                 (fingerprint, header_digest(headers)))


def source(conn):
    row = conn.execute('SELECT s.valid,s.fingerprint,o.token,h.hash,EXISTS(SELECT 1 FROM library_tracks),l.revision '
                       'FROM library_public_source s '
                       'LEFT JOIN library_public_headers h ON h.fingerprint=s.fingerprint '
                       'JOIN library_state l ON l.singleton=s.singleton '
                       'JOIN library_public_order o ON o.singleton=s.singleton '
                       'WHERE s.singleton=1 AND l.canonical=1').fetchone()
    if row is None or not row[0]:
        return None
    return {'fingerprint': row[1], 'ordering': row[2], 'headers': row[3], 'tracks': bool(row[4]), 'revision': row[5],
            'cursor': cursor(conn).to_list(), 'credits': cursor(conn, journal=CATALOG_JOURNAL).to_list()}


def sync_track_source(conn, metadata, position, changes, previous_values, previous_fingerprint):
    """Reprove one declared edit without rereading/hashing every stored row.

    Substituting only the edited fields proves that the candidate, including
    all other fields of this track, headers and track ordering, derives from
    the verified pre-edit source. Both proofs and the row/header hashes use
    the same detached values for the edited row and headers.
    Call inside the revision-checked write transaction; errors roll it back.
    """
    from shared.collection.library_fingerprint import header_digest, public_row_digest, track_edit_fingerprints
    tracks = metadata.tracks
    headers = metadata.public_headers()
    after = tracks[position].to_public_dict()
    if any(after[name] != value for name, value in changes.items()):
        raise ValueError('Candidate does not contain the declared edit')
    before, updated = track_edit_fingerprints(headers, tracks, position, after | previous_values, after)
    if before != previous_fingerprint:
        raise ValueError('Track edit requires an unchanged canonical source')
    conn.execute('INSERT INTO library_public_rows VALUES (?,?,?) ON CONFLICT(id) DO UPDATE SET '
                 'hash=excluded.hash,identity=excluded.identity WHERE hash IS NOT excluded.hash OR identity IS NOT excluded.identity',
                 (after['id'], public_row_digest(after), str(after['file_hash'] or after['id'] or '')))
    conn.execute('UPDATE library_public_source SET valid=1,fingerprint=? WHERE singleton=1', (updated,))
    # The check above proved these headers are the committed ones. Writing
    # their hash also gives a database upgraded before it had one its deltas.
    conn.execute('INSERT OR REPLACE INTO library_public_headers VALUES (1,?,?)',
                 (updated, header_digest(headers)))


def affected(conn, previous, expected, artwork_ids, identities):
    """Changes from `previous` to the committed `expected` source, or None.

    Returns `(ids, possibly_removed, order)` for the caller to read in this transaction.
    """
    from shared.sqlite_changes import Cursor
    if source(conn) != expected:
        return None
    events = changes_since(conn, Cursor.parse(previous['cursor']), Cursor.parse(expected['cursor']))
    credits = changes_since(conn, Cursor.parse(previous['credits']), Cursor.parse(expected['credits']),
                           journal=CATALOG_JOURNAL)
    if events is None or credits is None:
        return None
    canonical = {key: operation for kind, key, operation in events}
    ids = set(canonical) | set(artwork_ids) | {key for kind, key, _ in credits if kind == 'credit'}
    artists = [key for kind, key, _ in credits if kind == 'artist']
    for offset in range(0, len(artists), 500):
        batch = artists[offset:offset + 500]
        rows = conn.execute(
            f'SELECT track_id FROM track_artists WHERE artist_id IN ({",".join("?" for _ in batch)}) LIMIT ?',
            [*batch, MAX_KEYS + 1]).fetchall()
        if len(rows) > MAX_KEYS:
            return None
        ids.update(row[0] for row in rows)
        if len(ids) > MAX_KEYS:
            return None
    identities = list(identities)
    for offset in range(0, len(identities), 500):
        batch = identities[offset:offset + 500]
        rows = conn.execute(
            f'SELECT id FROM library_public_rows WHERE identity IN ({",".join("?" for _ in batch)}) LIMIT ?',
            [*batch, MAX_KEYS + 1]).fetchall()
        if len(rows) > MAX_KEYS:
            return None
        ids.update(row[0] for row in rows)
        if len(ids) > MAX_KEYS:
            return None
    if len(ids) > MAX_KEYS:
        return None
    possibly_removed = [key for key, first in canonical.items() if first != 'INSERT']
    order = ([row[0] for row in conn.execute('SELECT track_id FROM library_tracks ORDER BY position')]
             if previous['ordering'] != expected['ordering'] else None)
    return list(ids), possibly_removed, order
