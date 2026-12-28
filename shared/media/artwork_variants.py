"""Disposable artwork variants on disk, under one quota shared by every process.

Everything here can be drawn again, so nothing here waits for the disk. A
request reads a file or draws the picture and answers from memory; keeping the
picture is `write_behind` work, batched into one commit, with no `fsync`. The
price is paid after a power cut: a variant may come back empty or cut short and
the index may be damaged. Both are recognised and drawn or built again.
"""
from contextlib import contextmanager
from dataclasses import dataclass
import errno
import io
import logging
import os
from pathlib import Path
import re
import shutil
import sqlite3
import stat
import sys
import tempfile
import time

from shared.cooperative import native_lock, write_behind
from shared.media.artwork_flow import Flights, Interrupted, off_hub

log = logging.getLogger(__name__)
DEFAULT_LIMIT = 512 * 1024 * 1024
NAME = re.compile(r'[0-9a-f]{64}-(160|320|640|960|1280)-(square|original)-[a-zA-Z0-9_-]+\.jpg\Z')
#: How long a variant read in full stays trusted. Opening it again costs two
#: system calls on the loop and no thread, and its pages are still in memory.
RECENT_SECONDS = 60
RECENT_NAMES = 256
#: Drawn pictures that may wait in memory for a slow disk. Past this they are
#: sent and forgotten rather than piled up.
PENDING_BYTES = 32 * 1024 * 1024
#: How long the writer waits for another process that is using the index.
QUOTA_LOCK_SECONDS = 5
#: Errors that are about the disk or another process, not about what is in the index.
_NOT_DAMAGE = {sqlite3.SQLITE_BUSY, sqlite3.SQLITE_LOCKED, sqlite3.SQLITE_FULL, sqlite3.SQLITE_IOERR,
               sqlite3.SQLITE_CANTOPEN, sqlite3.SQLITE_READONLY, sqlite3.SQLITE_PERM, sqlite3.SQLITE_NOMEM,
               sqlite3.SQLITE_INTERRUPT}
_BOOKKEEPING = ('.quota.lock', 'variants.sqlite3', 'variants.sqlite3-journal')


@dataclass
class Variant:
    file: object
    size: int
    modified: float
    etag: str


@dataclass(frozen=True)
class _Pending:
    data: bytes
    modified: float
    newer_than: float


class _Damaged(Exception):
    """The index contradicts itself."""


def is_whole(data) -> bool:
    """Whether these bytes start and end like a JPEG. Without `fsync` a power
    cut can leave a file empty, short, or with an unwritten tail."""
    return len(data) > 4 and data[:2] == b'\xff\xd8' and data[-2:] == b'\xff\xd9'


def _sleep(seconds):
    """A real sleep: the patched one would start a second loop on this thread."""
    monkey = sys.modules.get('gevent.monkey')
    (monkey.get_original('time', 'sleep') if monkey else time.sleep)(seconds)


class VariantCache:
    def __init__(self, root, originals):
        self.root = Path(root)
        # What is remembered is names, times and, until it is written, a
        # picture just drawn. The guard covers dictionary updates only; the
        # writer lock is taken by the threads that do index work, never by the loop.
        self._guard, self._writer = native_lock(), native_lock()
        self._flights = Flights()
        self._recent = {}
        self._touched = {}
        self._pending = {}
        self._scheduled = False
        self._settled = None
        self.ready = False
        self.limit = DEFAULT_LIMIT
        raw = os.getenv('SOUNDSIBLE_ARTWORK_CACHE_MB', '512')
        try:
            value = int(raw)
            if value < 0:
                raise ValueError()
            self.limit = value * 1024 * 1024
        except ValueError:
            log.warning('Invalid SOUNDSIBLE_ARTWORK_CACHE_MB; using 512 MiB')
        cache, source = self.root.resolve(), Path(originals).resolve()
        self.safe = not (cache == source or cache in source.parents or source in cache.parents)
        if not self.safe:
            self.limit = 0
            log.warning('Artwork cache overlaps originals; retention disabled')

    # --- Reading: no lock, no index --------------------------------------------

    def recent(self, name, *, newer_than=0):
        """A variant that can be opened on the loop, or None. It was read in
        full less than a minute ago, or has just been drawn."""
        self._settle_when_due()
        pending = self._pending.get(name)
        if pending and pending.modified >= newer_than:
            return self._in_memory(name, pending.data, pending.modified)
        if self.limit <= 0 or self._recent.get(name, 0) <= time.monotonic():
            return None
        path = self.root / name
        if path.is_symlink():
            return None
        try:
            handle = open(path, 'rb')
        except OSError:
            self._recent.pop(name, None)
            return None
        try:
            info = os.fstat(handle.fileno())
        except BaseException:
            handle.close()
            raise
        if info.st_mtime < newer_than:
            handle.close()
            return None
        self._touched[name] = time.time()
        return Variant(handle, info.st_size, info.st_mtime, name)

    def find(self, name, *, newer_than=0):
        """A kept variant, or None. One not read lately is read off the loop first."""
        found = self.recent(name, newer_than=newer_than)
        if found is None and self.limit > 0 and off_hub(self._load, name, newer_than):
            found = self.recent(name, newer_than=newer_than)
        return found

    def read(self, name, *, newer_than=0):
        """A kept variant's bytes, or None."""
        pending = self._pending.get(name)
        if pending and pending.modified >= newer_than:
            return pending.data
        return off_hub(self._load, name, newer_than) if self.limit > 0 else None

    def _load(self, name, newer_than=0):
        """Read a variant in full, or None when it is missing, old or not whole.

        Reading it here also brings it into memory, so sending it does not make
        the loop wait for the disk."""
        path = self.root / name
        try:
            if path.is_symlink():
                return None
            with open(path, 'rb') as handle:
                info = os.fstat(handle.fileno())
                if not stat.S_ISREG(info.st_mode) or info.st_mtime < newer_than:
                    return None
                data = handle.read()
        except OSError:
            return None
        if not is_whole(data):
            log.info('Artwork variant %s is not whole; drawing it again', name)
            return None
        self._remember(name)
        return data

    def _remember(self, name):
        with self._guard:
            self._recent.pop(name, None)
            self._recent[name] = time.monotonic() + RECENT_SECONDS
            while len(self._recent) > RECENT_NAMES:
                self._recent.pop(next(iter(self._recent)))
        self._touched[name] = time.time()

    @staticmethod
    def _in_memory(name, data, modified):
        return Variant(io.BytesIO(data), len(data), modified, name)

    def open(self, name, generate, *, deadline=None, newer_than=0):
        """The variant as an open file the caller closes, drawn by
        `generate(output)` when it is not kept. Requests for one name share the work."""
        deadline = deadline if deadline is not None else time.monotonic() + 30
        if not NAME.fullmatch(name):
            raise ValueError('Invalid variant filename')

        def produce():
            if self.limit > 0 and off_hub(self._load, name, newer_than):
                return None
            output = io.BytesIO()
            generate(output)
            data, modified = output.getvalue(), time.time()
            if not is_whole(data):
                raise OSError('Artwork was not drawn completely')
            self.retain(name, data, modified=modified, newer_than=newer_than)
            return data, modified

        while True:
            if time.monotonic() >= deadline:
                raise Interrupted('Artwork cache deadline exceeded')
            found = self.recent(name, newer_than=newer_than)
            if found:
                return found
            drawn = self._flights.run(name, produce, deadline)
            if drawn:
                return self._in_memory(name, *drawn)

    # --- Writing: one deferred job for everything ---------------------------------

    def retain(self, name, data, *, modified=None, newer_than=0):
        """Keep a drawn picture, some time after this returns, if there is room."""
        if not self.safe or not 0 < len(data) <= self.limit:
            return
        waiting = sum(len(item.data) for item in list(self._pending.values()))
        if waiting + len(data) > PENDING_BYTES:
            log.warning('Artwork variant not kept: the disk is too far behind')
            return
        self._pending[name] = _Pending(data, modified or time.time(), newer_than)
        self._schedule()

    def _settle_when_due(self):
        """Use is recorded at most once a minute, for all variants together."""
        if self.safe and (self._settled is None or time.monotonic() - self._settled > RECENT_SECONDS):
            self._schedule()

    def _schedule(self):
        if self._scheduled:
            return
        self._scheduled = True
        self._settled = time.monotonic()
        if not write_behind(self.settle):
            self._scheduled = False
            self._pending.clear()

    def settle(self):
        """Admit what is waiting, record use, and bring the cache under its
        quota. Runs on the writer's thread and never raises for the disk."""
        self._scheduled = False
        entries = dict(self._pending)
        try:
            with self._writer, self._quota_lock():
                try:
                    self._update(entries)
                except (sqlite3.DatabaseError, UnicodeDecodeError, _Damaged) as exc:
                    # Damage takes many shapes (a schema that is not text, an
                    # impossible statement), and what is lost by building the
                    # index again is a few milliseconds. A disk that is full,
                    # busy or failing would refuse the new one as well.
                    if (getattr(exc, 'sqlite_errorcode', 0) & 0xFF) in _NOT_DAMAGE:
                        raise
                    log.warning('Artwork variant index is damaged; building it again')
                    self.ready = False
                    for suffix in ('', '-journal'):
                        (self.root / f'variants.sqlite3{suffix}').unlink(missing_ok=True)
                    self._update(entries)
        except (OSError, sqlite3.Error, UnicodeDecodeError, _Damaged):
            self.ready = False
            log.warning('Artwork variants could not be kept', exc_info=True)
        finally:
            for name, entry in entries.items():
                if self._pending.get(name) is entry:
                    del self._pending[name]

    @contextmanager
    def _quota_lock(self):
        """One process at a time counts, evicts and publishes."""
        self.root.mkdir(parents=True, exist_ok=True)
        for name in _BOOKKEEPING:
            if (self.root / name).is_symlink():
                raise OSError('Symlink in artwork cache bookkeeping')
        until = time.monotonic() + QUOTA_LOCK_SECONDS
        with open(self.root / '.quota.lock', 'a+b') as handle:
            handle.seek(0, 2)
            if not handle.tell():
                handle.write(b'0')
                handle.flush()
            handle.seek(0)
            while True:
                try:
                    if os.name == 'nt':
                        import msvcrt
                        msvcrt.locking(handle.fileno(), msvcrt.LK_NBLCK, 1)
                    else:
                        import fcntl
                        fcntl.flock(handle.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
                    break
                except OSError as exc:
                    if exc.errno not in (errno.EACCES, errno.EAGAIN, errno.EDEADLK):
                        raise
                    if time.monotonic() >= until:
                        raise OSError('Another process holds the artwork cache') from exc
                    _sleep(.01)
            try:
                yield
            finally:
                handle.seek(0)
                if os.name == 'nt':
                    msvcrt.locking(handle.fileno(), msvcrt.LK_UNLCK, 1)
                else:
                    fcntl.flock(handle.fileno(), fcntl.LOCK_UN)

    def _open_index(self, path: Path):
        # The quota lock already keeps other writers out, so never wait in SQLite.
        db = sqlite3.connect(path, timeout=0, isolation_level=None)
        try:
            db.execute('PRAGMA cache_size=-512')
            # No commit waits for the disk. The rollback journal still makes a
            # killed process harmless; only a power cut can damage the file, and
            # `_reconcile` checks it. PERSIST saves a create and a delete each time.
            db.execute('PRAGMA synchronous=OFF')
            db.execute('PRAGMA journal_mode=PERSIST')
            db.executescript("""
                CREATE TABLE IF NOT EXISTS variants(name TEXT PRIMARY KEY, bytes INTEGER, used REAL);
                CREATE INDEX IF NOT EXISTS variants_lru ON variants(used,name);
                CREATE TABLE IF NOT EXISTS state(singleton INTEGER PRIMARY KEY,bytes INTEGER,dirty INTEGER);
                INSERT OR IGNORE INTO state VALUES(1,0,1);
            """)
            return db
        except BaseException:
            db.close()
            raise

    def _connect_index(self):
        from shared.database import is_sqlite_corruption_error, quarantine_corrupt_sqlite

        path = self.root / 'variants.sqlite3'
        try:
            return self._open_index(path)
        except sqlite3.DatabaseError as exc:
            if not is_sqlite_corruption_error(exc):
                raise
            quarantine_corrupt_sqlite(path)
            self.ready = False
            return self._open_index(path)

    def _update(self, entries):
        db = self._connect_index()
        staged = []
        try:
            if not self.ready or db.execute('SELECT dirty FROM state').fetchone()[0]:
                self._reconcile(db)
            db.execute('BEGIN IMMEDIATE')
            try:
                touched, self._touched = self._touched, {}
                db.executemany('UPDATE variants SET used=? WHERE name=? AND used<?',
                               [(used, name, used) for name, used in list(touched.items())])
                total = self._evict(db, db.execute('SELECT bytes FROM state').fetchone()[0])
                for name, entry in entries.items():
                    total = self._admit(db, total, name, entry, staged)
                db.execute('UPDATE state SET bytes=?', (total,))
                # A batch larger than the quota evicts its own first pictures.
                admitted = [item for item in staged if db.execute(
                    'SELECT 1 FROM variants WHERE name=?', (item[1],)).fetchone()]
                db.execute('COMMIT')
            except BaseException:
                if db.in_transaction:
                    db.execute('ROLLBACK')
                raise
            # Counted before they appear: a crash here leaves records without
            # files, which only makes the cache look fuller until the next start.
            for staging, name in admitted:
                os.replace(staging, self.root / name)
                self._remember(name)
        finally:
            db.close()
            for staging, _ in staged:
                Path(staging).unlink(missing_ok=True)

    def _admit(self, db, total, name, entry, staged):
        path, size = self.root / name, len(entry.data)
        if size > self.limit or path.is_symlink():
            return total
        recorded = db.execute('SELECT bytes FROM variants WHERE name=?', (name,)).fetchone()
        if self._load(name, entry.newer_than):  # Another process drew it first.
            if recorded is None:
                kept = path.stat().st_size
                db.execute('INSERT INTO variants VALUES(?,?,?)', (name, kept, time.time()))
                total += kept
            return total
        try:
            path.unlink(missing_ok=True)
        except OSError:
            return total
        if recorded:
            db.execute('DELETE FROM variants WHERE name=?', (name,))
            total -= recorded[0]
        total = self._evict(db, total, size)
        if total + size > self.limit:
            return total
        handle, staging = tempfile.mkstemp(prefix='.variant-', dir=self.root)
        staged.append((staging, name))
        with os.fdopen(handle, 'wb') as output:
            output.write(entry.data)
        # The time it was drawn, which its first answer already announced.
        os.utime(staging, (time.time(), entry.modified))
        db.execute('INSERT INTO variants VALUES(?,?,?)', (name, size, time.time()))
        return total + size

    def _evict(self, db, total, incoming=0):
        """Remove the least recently used until `incoming` fits; the new total.

        Files go before the commit that forgets them, so a crash can leave a
        record without a file but never a file that nothing counts."""
        if total + incoming <= self.limit:
            return total
        target = max(incoming, int(self.limit * .9)) - incoming
        # Iterate via indexed keyset pages. Failed unlinks advance too.
        last = (-1.0, '')
        while total > target:
            rows = db.execute('SELECT name,bytes,used FROM variants WHERE (used,name)>(?,?) '
                              'ORDER BY used,name LIMIT 100', last).fetchall()
            if not rows:
                break
            for name, size, used in rows:
                last = (used, name)
                if not NAME.fullmatch(name) or (self.root / name).is_symlink():
                    continue
                try:
                    (self.root / name).unlink(missing_ok=True)
                except OSError:
                    continue
                db.execute('DELETE FROM variants WHERE name=?', (name,))
                total -= size
                if total <= target:
                    break
        return total

    def _reconcile(self, db):
        """Make the index describe the directory, once per process and after damage."""
        if db.execute('PRAGMA integrity_check(1)').fetchone()[0] != 'ok':
            raise _Damaged()
        db.execute('PRAGMA temp_store=FILE')
        db.execute('PRAGMA temp.cache_size=-512')
        db.execute('CREATE TEMP TABLE seen(name TEXT PRIMARY KEY)')
        total = 0
        db.execute('BEGIN IMMEDIATE')
        try:
            with os.scandir(self.root) as entries:
                for entry in entries:
                    if entry.is_symlink():
                        continue
                    if NAME.fullmatch(entry.name) and entry.is_file(follow_symlinks=False):
                        info = entry.stat(follow_symlinks=False)
                        if not info.st_size:
                            Path(entry.path).unlink(missing_ok=True)
                            continue
                        db.execute('INSERT INTO variants VALUES(?,?,?) ON CONFLICT(name) DO UPDATE SET bytes=excluded.bytes',
                                   (entry.name, info.st_size, info.st_mtime))
                        db.execute('INSERT INTO seen VALUES(?)', (entry.name,))
                        total += info.st_size
                    elif re.fullmatch(r'\.variant-[a-z0-9_]{8}', entry.name) and entry.is_file(follow_symlinks=False):
                        # Publication staging only exists while holding the
                        # same cross-process lock; these are crash leftovers.
                        Path(entry.path).unlink(missing_ok=True)
                    elif entry.name in ('.image-workers', '.image-http') and entry.is_dir(follow_symlinks=False):
                        self._remove_old_staging(entry.path)
            db.execute('DELETE FROM variants WHERE name NOT IN (SELECT name FROM seen)')
            db.execute('UPDATE state SET bytes=?,dirty=0', (total,))
            db.execute('COMMIT')
        except BaseException:
            if db.in_transaction:
                db.execute('ROLLBACK')
            raise
        self.ready = True

    @staticmethod
    def _remove_old_staging(directory):
        """Image workers used to exchange files here. Drop what a crash of such
        a version left; a day is far beyond any job another one could be running."""
        for job in Path(directory).glob('.job-*'):
            if not job.is_symlink() and time.time() - job.lstat().st_mtime > 86400:
                shutil.rmtree(job, ignore_errors=True)
