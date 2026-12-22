"""Persistent artwork originals; disposable, bounded presentation variants.

The index and objects live together in data/artwork and must be backed up
 together. Nothing here fetches audio or depends on a user's library snapshot.

Two things are durable in different degrees. An original is flushed to disk
before the index names it, and so is a commit that records what a person chose
(a cover set or removed by hand, the album image picked with a download, and
their move to a new track id). What the engine worked out by itself is
committed to the write-ahead log without a flush: it survives the process, and
a power cut can lose the last half minute of it, never damage it.
"""
from __future__ import annotations

from contextlib import contextmanager
import hashlib
import io
import os
import logging
from pathlib import Path
import sqlite3
import tempfile
import time
import threading
import weakref

from PIL import Image, ImageOps
from collections import OrderedDict

from shared.cooperative import native_lock, write_behind
from shared.media.artwork_flow import Lanes, off_hub
from shared.runtime import get_cache_dir, get_data_dir
from shared.sqlite_revision import install_revision, read_revision

log = logging.getLogger(__name__)

SIZES = (160, 320, 640, 960, 1280)
MAX_BYTES = 20 * 1024 * 1024
MAX_PIXELS = 40_000_000
_REF_BATCH_SIZE = 500
TRANSFORM = "jpeg90-v1"
#: By the format the index recorded. Pillow's own table is empty until the
#: process decodes something, which the engine leaves to its workers. An MPO is
#: a JPEG with more pictures after the first.
MIME_TYPES = {"JPEG": "image/jpeg", "MPO": "image/jpeg", "PNG": "image/png", "GIF": "image/gif",
              "WEBP": "image/webp", "AVIF": "image/avif", "BMP": "image/bmp", "TIFF": "image/tiff"}
#: Sources that record a person's decision rather than the engine's.
CHOSEN = ("manual", "none")
#: Commits left in the write-ahead log before a checkpoint copies them into the
#: index. Checkpoints flush, so they happen on the deferred writer's thread.
_CHECKPOINT_COMMITS = 200
_REMEMBERED = 4096
_REMEMBER_SECONDS = 60


def open_image(data: bytes) -> Image.Image:
    if len(data) > MAX_BYTES:
        raise ValueError("Artwork exceeds byte limit")
    with Image.open(io.BytesIO(data)) as image:
        if image.width * image.height > MAX_PIXELS:
            raise ValueError("Artwork exceeds pixel limit")
        return ImageOps.exif_transpose(image).convert("RGB")


def atomic_write(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, temporary = tempfile.mkstemp(dir=path.parent, prefix=".artwork-")
    try:
        with os.fdopen(fd, "wb") as handle:
            handle.write(data)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(temporary, path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def _flush_directory(path: Path) -> None:
    """Make renames in it last through a power cut, where directories can be opened."""
    if os.name == 'nt' or not path.is_dir():
        return
    handle = os.open(path, os.O_RDONLY)
    try:
        os.fsync(handle)
    finally:
        os.close(handle)


class ArtworkStore:
    def __init__(self, root: Path, cache: Path):
        self.root, self.cache = Path(root), Path(cache)
        from shared.media.artwork_variants import VariantCache
        self._variants = VariantCache(self.cache, self.root)
        # Covers being opened. The rest of a page waits here for its turn.
        self._generation = Lanes(16)
        self._dimensions = OrderedDict()
        #: What resolution last said about a video's pictures (`artwork_sources`).
        self.observations: dict = {}
        self._remembered: dict = {}
        self._remembered_version = None
        self._anchor = None
        self._anchor_guard = native_lock()
        self._wal = False
        self._commits = 0
        off_hub(self._prepare)

    def _prepare(self):
        self.root.mkdir(parents=True, exist_ok=True)
        # In write-ahead mode readers never wait for a commit. The last
        # connection to close would flush the log, and every use opens and
        # closes one, so this one stays open for as long as the store. It also
        # tells, without reading the disk, whether anything was committed since.
        anchor = sqlite3.connect(self.root / "index.sqlite3", timeout=30, check_same_thread=False)
        try:
            self._wal = anchor.execute("PRAGMA journal_mode=WAL").fetchone()[0].lower() == "wal"
        except sqlite3.OperationalError:
            log.warning("Artwork index stays without a write-ahead log", exc_info=True)
        with self.connect() as db:
            db.executescript("""
                CREATE TABLE IF NOT EXISTS objects (
                    hash TEXT PRIMARY KEY, width INTEGER, height INTEGER,
                    format TEXT, bytes INTEGER
                );
                CREATE TABLE IF NOT EXISTS refs (
                    track_id TEXT PRIMARY KEY, hash TEXT, source TEXT,
                    revision INTEGER NOT NULL DEFAULT 1
                );
                CREATE TABLE IF NOT EXISTS overrides (
                    account TEXT, track_id TEXT, hash TEXT, source TEXT,
                    revision INTEGER NOT NULL, PRIMARY KEY(account,track_id)
                );
                CREATE TABLE IF NOT EXISTS recovery (
                    track_id TEXT PRIMARY KEY, state TEXT, attempts INTEGER DEFAULT 0,
                    next_try REAL DEFAULT 0, detail TEXT
                );
            """)

            install_revision(db, ("objects", "refs", "overrides"))
            from shared.sqlite_changes import install_changes
            install_changes(db, (('refs', 'track', 'track_id'), ('overrides', 'track', 'track_id'), ('objects', 'object', 'hash')))
            db.execute('CREATE INDEX IF NOT EXISTS refs_hash ON refs(hash)')
            db.execute('CREATE INDEX IF NOT EXISTS overrides_hash ON overrides(hash, track_id)')
        anchor.execute("PRAGMA busy_timeout=0")
        anchor.execute("PRAGMA data_version").fetchone()
        self._anchor = anchor
        self._close_anchor = weakref.finalize(self, anchor.close)

    def close(self):
        """Release the standing connection; the store still works, a little slower."""
        with self._anchor_guard:
            self._anchor = None
            self._close_anchor()

    def _version(self):
        """Changes whenever any other connection, in any process, commits."""
        with self._anchor_guard:
            if self._anchor is None:
                return None
            try:
                return self._anchor.execute("PRAGMA data_version").fetchone()[0]
            except sqlite3.Error:
                return None

    def remembered(self, key, load):
        """`load()`, read off the loop, and its last answer until the index changes.

        One cover request asks for the same reference several times. The answer
        expires by itself too, because it may also say that a file exists."""
        version = self._version()
        if version is None:
            return off_hub(load)
        if version != self._remembered_version:
            self._remembered, self._remembered_version = {}, version
        remembered = self._remembered
        known = remembered.get(key)
        if known and known[0] > time.monotonic():
            return known[1]
        value = off_hub(load)
        # `remembered` is the dictionary of the version read before the query. A
        # commit since then has replaced it, so a stale answer cannot come back.
        if len(remembered) >= _REMEMBERED:
            remembered.clear()
        remembered[key] = (time.monotonic() + _REMEMBER_SECONDS, value)
        return value

    @property
    def variants(self):
        """The disk cache of presentation variants. Podcast artwork keeps its
        sizes here too, so both share one quota and one eviction order."""
        return self._variants

    def change_state(self):
        from shared.sqlite_changes import cursor
        with self.connect() as db:
            db.execute('BEGIN')
            return {'token': read_revision(db), 'cursor': cursor(db).to_list()}

    def changed_tracks(self, previous, expected):
        from shared.sqlite_changes import Cursor, changes_since, MAX_KEYS
        with self.connect() as db:
            db.execute('BEGIN')
            if read_revision(db) != expected['token']:
                return None
            events = changes_since(db, Cursor.parse(previous['cursor']), Cursor.parse(expected['cursor']))
            if events is None:
                return None
            ids = {key for kind, key, operation in events if kind == 'track'}
            objects = [key for kind, key, operation in events if kind == 'object']
            for offset in range(0, len(objects), 500):
                batch = objects[offset:offset + 500]
                placeholders = ",".join("?" for _ in batch)
                # Limit each indexed scan before deduplicating. Several
                # account overrides can refer to the same track and object.
                for table in ('refs', 'overrides'):
                    rows = db.execute(
                        f'SELECT track_id FROM {table} WHERE hash IN ({placeholders}) LIMIT ?',
                        [*batch, MAX_KEYS + 1]).fetchall()
                    if len(rows) > MAX_KEYS:
                        return None
                    ids.update(row[0] for row in rows)
                    if len(ids) > MAX_KEYS:
                        return None
            return ids

    def public_revision(self) -> str:
        with self.connect() as db:
            return read_revision(db)

    @contextmanager
    def connect(self, *, timeout=30, durable=False):
        """One transaction on the index. `durable` waits until the disk has it:
        for what a person chose, which nothing could work out again."""
        db = sqlite3.connect(self.root / "index.sqlite3", timeout=timeout)
        db.row_factory = sqlite3.Row
        try:
            # Without a write-ahead log only FULL is safe across a power cut.
            db.execute(f"PRAGMA synchronous={'FULL' if durable or not self._wal else 'NORMAL'}")
            db.execute("PRAGMA wal_autocheckpoint=0")
            before = db.total_changes
            with db:
                yield db
            self._commits += db.total_changes > before
        finally:
            db.close()
        if self._wal and self._commits >= _CHECKPOINT_COMMITS:
            self._commits = 0
            write_behind(self._checkpoint)

    def _checkpoint(self):
        db = sqlite3.connect(self.root / "index.sqlite3")
        try:
            db.execute("PRAGMA wal_checkpoint(PASSIVE)")
        finally:
            db.close()

    def put(self, data: bytes, *, background: bool = False) -> str:
        """Keep an original under its hash. `background` lets requests go first."""
        def look_up():
            digest = hashlib.sha256(data).hexdigest()
            with self.connect() as db:
                known = db.execute('SELECT width,height FROM objects WHERE hash=?', (digest,)).fetchone()
            return digest, tuple(known) if known and (self.root / 'objects' / digest).is_file() else None

        def keep():
            path = self.root / 'objects' / digest
            if not path.exists():
                atomic_write(path, data)
            with self.connect() as db:
                db.execute('INSERT OR IGNORE INTO objects VALUES (?, ?, ?, ?, ?)',
                           (digest, info['width'], info['height'], info['format'], len(data)))

        digest, dimensions = off_hub(look_up)
        if dimensions is None:
            from shared.media.artwork_worker import image_info
            info = image_info(data, background=background)
            off_hub(keep)
            dimensions = info['width'], info['height']
        self._remember_dimensions(digest, *dimensions)
        return digest

    def put_file(self, path) -> str:
        return self.put(off_hub(Path(path).read_bytes))

    def _remember_dimensions(self, digest, width, height):
        self._dimensions[digest] = (width, height)
        self._dimensions.move_to_end(digest)
        if len(self._dimensions) > 256:
            self._dimensions.popitem(last=False)

    def _present(self, ref) -> bool:
        return bool(ref and ref['hash'] and (self.root / 'objects' / ref['hash']).is_file())

    def _shared(self, track_id):
        """The shared reference of a track, and whether its original is there."""
        def load():
            with self.connect() as db:
                row = db.execute("SELECT refs.*, width, height, format, bytes FROM refs "
                                 "LEFT JOIN objects ON objects.hash=refs.hash WHERE track_id=?", (track_id,)).fetchone()
            ref = dict(row) if row else None
            return ref, self._present(ref)
        return self.remembered(('shared', track_id), load)

    def ref(self, track_id: str):
        ref, _ = self._shared(track_id)
        return dict(ref) if ref else None

    def bind(self, track_id: str, digest: str | None, source: str | None,
             *, expected_revision: int | None = None, only_missing: bool = False) -> bool:
        def write():
            chosen = source in CHOSEN
            if chosen and digest:
                _flush_directory(self.root / 'objects')
            with self.connect(durable=chosen) as db:
                db.execute("BEGIN IMMEDIATE")
                row = db.execute("SELECT * FROM refs WHERE track_id=?", (track_id,)).fetchone()
                if only_missing and row:
                    return False
                if expected_revision is not None and (row["revision"] if row else 0) != expected_revision:
                    return False
                if row and row["hash"] == digest and row["source"] == source:
                    return True
                db.execute("INSERT INTO refs VALUES (?, ?, ?, ?) ON CONFLICT(track_id) DO UPDATE SET "
                           "hash=excluded.hash, source=excluded.source, revision=excluded.revision",
                           (track_id, digest, source, (row["revision"] + 1) if row else 1))
                db.execute('UPDATE recovery SET next_try=0 WHERE track_id=?', (track_id,))
            return True

        return off_hub(write)

    def _effective(self, track_id):
        from shared.identity.user_context import current_user_id
        account = current_user_id()
        if not account:
            return self._shared(track_id)

        def load():
            with self.connect() as db:
                row = db.execute(
                    'WITH choice AS ('
                    'SELECT track_id,hash,source,revision,account,1 AS priority FROM overrides WHERE account=? AND track_id=? '
                    'UNION ALL SELECT track_id,hash,source,revision,NULL AS account,0 AS priority FROM refs WHERE track_id=?) '
                    'SELECT choice.*,width,height,format,bytes FROM choice LEFT JOIN objects ON objects.hash=choice.hash '
                    'ORDER BY priority DESC LIMIT 1', (account, track_id, track_id)).fetchone()
            ref = dict(row) if row else None
            return ref, self._present(ref)
        return self.remembered(('effective', account, track_id), load)

    def effective_ref(self, track_id):
        """Account choices shadow a shared source; tombstones are real refs."""
        ref, _ = self._effective(track_id)
        return dict(ref) if ref else None

    def effective_path(self, track_id):
        ref, present = self._effective(track_id)
        return str(self.root / 'objects' / ref['hash']) if present else None

    def bind_override(self, track_id, digest, source, *, automatic=False, expected_revision=None, selection_token=None, selection_lease=None):
        from shared.identity.user_context import require_user_id
        account = require_user_id()

        def write():
            chosen = source in CHOSEN
            if chosen and digest:
                _flush_directory(self.root / 'objects')
            with self.connect(durable=chosen) as db:
                db.execute('BEGIN IMMEDIATE')
                row = db.execute('SELECT source,revision FROM overrides WHERE account=? AND track_id=?',
                                 (account, track_id)).fetchone()
                # Automatic acquisition cannot overwrite a manual choice or removal.
                if selection_token:
                    choice = db.execute('SELECT token,lease FROM selections WHERE account=? AND track_id=?',
                                        (account, track_id)).fetchone()
                    if not choice or choice[0] != selection_token or choice[1] != selection_lease:
                        return False
                if automatic and row and row['source'] in CHOSEN:
                    return False
                if expected_revision is not None and (row['revision'] if row else 0) != expected_revision:
                    return False
                db.execute('INSERT INTO overrides VALUES (?,?,?,?,?) ON CONFLICT(account,track_id) '
                           'DO UPDATE SET hash=excluded.hash,source=excluded.source,revision=excluded.revision',
                           (account, track_id, digest, source, row['revision'] + 1 if row else 1))
                if selection_token:
                    db.execute('UPDATE selections SET attempts=-1,next_try=1e20,lease=NULL '
                               'WHERE account=? AND track_id=? AND token=? AND lease=?',
                               (account, track_id, selection_token, selection_lease))
            return True

        return off_hub(write)

    def remap(self, aliases: dict[str, str]) -> None:
        # Copy before the library transaction; retain the old reference so a
        # failed transaction or another account still using it remains valid.
        from shared.identity.user_context import current_user_id
        account = current_user_id()

        def write():
            # The library is about to forget the old ids; a manual choice must
            # not be left behind on them.
            with self.connect(durable=True) as db:
                for old, new in aliases.items():
                    if account and db.execute("SELECT 1 FROM sqlite_master WHERE name='selections'").fetchone():
                        db.execute('INSERT INTO selections SELECT account,?,video_id,token,attempts,next_try,issued,NULL '
                                   'FROM selections WHERE account=? AND track_id=? ON CONFLICT(account,track_id) DO UPDATE SET '
                                   'video_id=excluded.video_id,token=excluded.token,attempts=excluded.attempts,'
                                   'next_try=excluded.next_try,issued=excluded.issued,lease=NULL '
                                   'WHERE issued<excluded.issued', (new, account, old))
                    if account:
                        db.execute('INSERT OR IGNORE INTO overrides SELECT account,?,hash,source,revision '
                                   'FROM overrides WHERE account=? AND track_id=?', (new, account, old))
                    db.execute("INSERT OR IGNORE INTO refs SELECT ?, hash, source, revision FROM refs WHERE track_id=?",
                               (new, old))

        off_hub(write)

    def path(self, track_id: str) -> str | None:
        ref, present = self._shared(track_id)
        return str(self.root / "objects" / ref["hash"]) if present else None

    def open_original(self, digest: str):
        """An original as an open file the caller closes, already read into
        memory by the system so that sending it does not hold up the loop."""
        from shared.media.artwork_variants import Variant

        def load():
            handle = open(self.root / 'objects' / digest, 'rb')
            try:
                while handle.read(1024 * 1024):
                    pass
                handle.seek(0)
                info = os.fstat(handle.fileno())
            except BaseException:
                handle.close()
                raise
            return Variant(handle, info.st_size, info.st_mtime, digest)
        return off_hub(load)

    def open_variant(self, digest: str, size: int, square: bool = False):
        """Return an open file; caller owns it until the HTTP response closes."""
        if size not in SIZES or len(digest) != 64 or any(c not in "0123456789abcdef" for c in digest):
            raise ValueError("Invalid artwork variant")
        deadline = time.monotonic() + 30
        dimensions = self._dimensions.get(digest)
        if dimensions is None:
            def load():
                with self.connect() as db:
                    return db.execute('SELECT width,height FROM objects WHERE hash=?', (digest,)).fetchone()
            row = off_hub(load)
            if row:
                dimensions = tuple(row)
                self._remember_dimensions(digest, *dimensions)
        if dimensions:
            edge = min(dimensions) if square else max(dimensions)
            size = next((bucket for bucket in SIZES if bucket >= min(size, edge)), SIZES[-1])
        name = f"{digest}-{size}-{'square' if square else 'original'}-{TRANSFORM}.jpg"

        def generate(output):
            from shared.media.artwork_worker import draw
            output.write(draw(self.root / 'objects' / digest, [(size, square)], deadline=deadline)[0])

        hit = self._variants.recent(name)
        if hit:
            return hit
        with self._generation.turn(deadline):
            return self._variants.open(name, generate, deadline=deadline)

    def variant(self, digest: str, size: int, square: bool = False) -> Path:
        """Compatibility path lookup; HTTP must use open_variant to pin reads."""
        variant = self.open_variant(digest, size, square)
        try:
            path = self.cache / variant.etag
            if not path.is_file():
                # A picture just drawn is answered from memory before it is kept.
                off_hub(self._variants.settle)
            if not path.is_file():
                raise OSError("Variant not retained; use open_variant")
            return path
        finally:
            variant.file.close()

    def annotate(self, tracks: list[dict]) -> None:
        ids = list(dict.fromkeys(track.get("id") for track in tracks if isinstance(track.get("id"), str)))
        if not ids:
            return
        refs = {}
        with self.connect() as db:
            # All batches see the same artwork revisions, just as one SELECT
            # did, without materializing references outside the requested set.
            db.execute("BEGIN")
            for offset in range(0, len(ids), _REF_BATCH_SIZE):
                batch = ids[offset:offset + _REF_BATCH_SIZE]
                placeholders = ",".join("?" for _ in batch)
                refs.update((row["track_id"], dict(row)) for row in db.execute(
                    "SELECT track_id, refs.hash, revision, width, height FROM refs "
                    "LEFT JOIN objects ON refs.hash=objects.hash "
                    f"WHERE refs.track_id IN ({placeholders})", batch))
            from shared.identity.user_context import current_user_id
            account = current_user_id()
            if account:
                for offset in range(0, len(ids), _REF_BATCH_SIZE):
                    batch = ids[offset:offset + _REF_BATCH_SIZE]
                    placeholders = ','.join('?' for _ in batch)
                    refs.update((row['track_id'], dict(row)) for row in db.execute(
                        'SELECT track_id,overrides.hash,revision,width,height FROM overrides '
                        'LEFT JOIN objects ON objects.hash=overrides.hash '
                        f'WHERE account=? AND track_id IN ({placeholders})', [account, *batch]))
        from shared.identity.user_context import current_user_id
        scope = hashlib.sha256((current_user_id() or 'shared').encode()).hexdigest()[:16]
        for track in tracks:
            ref = refs.get(track.get('id'))
            if ref:
                track['artwork_scope'] = scope
                track['artwork_revision'] = f"{ref['hash'] or 'none'}-{ref['revision']}"
                track['artwork_width'] = ref['width']
                track['artwork_height'] = ref['height']


_stores: dict[tuple[Path, Path], ArtworkStore] = {}
_store_lock = threading.Lock()


def artwork_store() -> ArtworkStore:
    key = (get_data_dir() / "artwork", get_cache_dir() / "artwork")
    store = _stores.get(key)
    if store:
        return store
    with _store_lock:
        if key not in _stores:
            _stores[key] = ArtworkStore(*key)
            # An engine has one. A process that changes directories (tests,
            # tools) must not keep a connection open to each of them.
            while len(_stores) > 4:
                _stores.pop(next(iter(_stores))).close()
        return _stores[key]


_YT_IMAGE_USER_AGENT = "Mozilla/5.0 (Windows NT 10.0; rv:109.0) Gecko/20100101 Firefox/115.0"
_image_session = None
_image_session_lock = threading.Lock()


def download_image(url: str) -> bytes | None:
    """Fetch an image, or None. YouTube's thumbnail hosts get a browser UA."""
    global _image_session
    if not url:
        return None
    import requests
    from urllib.parse import urlparse

    host = (urlparse(url).netloc or "").lower()
    headers = None
    if "ytimg.com" in host or "youtube.com" in host or "img.youtube" in host:
        headers = {"User-Agent": _YT_IMAGE_USER_AGENT}
    with _image_session_lock:
        if _image_session is None:
            _image_session = requests.Session()
    try:
        response = _image_session.get(url, timeout=10, headers=headers)
        response.raise_for_status()
        return response.content
    except Exception:
        return None
