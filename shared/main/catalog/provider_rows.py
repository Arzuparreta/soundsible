"""What the public providers answered to a search, kept for the next one.

A search waits on Deezer, YouTube and MusicBrainz, and their answers are the
same for everybody: the rows depend on the provider and on the words asked,
never on who asked. So they are kept here once per provider and per query, for
every account, while the library part and the ranking are worked out again for
each caller (`shared.main.catalog.search`). Nothing about an account may be
stored here.

Three rules make a search cheap without making it wrong:

- **One request per question.** Whoever asks first starts the request; everyone
  who asks while it runs joins it. It belongs to nobody, so a listener who types
  another letter, or an answer that stopped waiting, does not end it: what it
  brings is kept either way.
- **Old rows beat no rows.** Past `Lifetime.fresh` the rows are still served, at
  once, while one request in the background replaces them. A catalogue moves in
  days; a listener notices a second.
- **Nothing is not remembered for long.** An empty answer or a failure is held
  for moments, enough for the two stages of one search and a burst of typing,
  and never replaces rows that can still be served.

The rows outlive a restart in a small SQLite file under the cache directory. It
is disposable: a file that cannot be read is thrown away and filled again. A
query is only ever written as a SHA-256, like the durable YouTube candidate
cache does. Reads run on a native thread and writes behind the loop
(`shared.cooperative`), so a slow disk never holds a request.
"""

from __future__ import annotations

import hashlib
import json
import logging
import sqlite3
import threading
import time
import zlib
from collections import OrderedDict
from concurrent.futures import Future
from contextvars import Context
from pathlib import Path
from typing import Any, Callable, Iterable, Mapping, NamedTuple, Optional

from shared.cooperative import native_lock, off_loop, write_behind
from shared.runtime import get_cache_dir
from shared.text_utils import normalize_text, sanitize_cli_message

logger = logging.getLogger(__name__)

Rows = list[dict[str, Any]]


class Lifetime(NamedTuple):
    """How long rows are served without asking again, and at all (seconds)."""

    fresh: float
    usable: float


_HOUR, _DAY = 3600.0, 86400.0
#: Fresh is how long a listener can miss a new release or upload by repeating a
#: search: half a day. Usable is how wrong old rows can get. A YouTube video may
#: have been taken down, and playing its row then fails, so those last least.
#: MusicBrainz only corroborates names, which hardly change, and is the slowest
#: and most rationed of the four, so it is asked least.
LIFETIMES: dict[str, Lifetime] = {
    "deezer": Lifetime(12 * _HOUR, 14 * _DAY),
    "deezer_albums": Lifetime(12 * _HOUR, 14 * _DAY),
    "youtube": Lifetime(12 * _HOUR, 5 * _DAY),
    "musicbrainz": Lifetime(3 * _DAY, 30 * _DAY),
}
#: An empty answer is often a provider having a bad moment, or a word half typed.
EMPTY_SEC = 60.0
#: Long enough for the complete answer to see the failure the quick one caused,
#: short enough that searching again is a real second attempt.
FAILURE_SEC = 5.0

#: Requests running at once per provider. They outlive the answers that asked
#: for them, so typing against a stalled provider would otherwise pile them up.
#: MusicBrainz takes one request per second from the whole station, Classic and
#: discovery included: two waiting searches is all it can spare.
_MAX_RUNNING = {"musicbrainz": 2}
_MAX_RUNNING_DEFAULT = 8

#: The layer in front of the disk, in entries and in characters of JSON. A
#: provider's answer is 10-40 KB, a whole search about 100 KB.
_MEMORY_ENTRIES = 512
_MEMORY_CHARS = 12 * 1024 * 1024
_HELD_ENTRIES = 1024
#: The file, in rows and in compressed bytes (about 4 KB each).
_DISK_ROWS = 8000
_DISK_BYTES = 32 * 1024 * 1024
#: Trimming reads the whole index, so it happens once in this many writes.
_TRIM_EVERY = 100
#: A clock set back leaves rows stored "in the future" that would never age.
_CLOCK_SKEW_SEC = 300.0

#: Part of every key. Raise it when the shape or meaning of a provider's rows
#: changes, so an upgraded station does not serve the old ones.
_ROWS_VERSION = 1

_SCHEMA = (
    "CREATE TABLE IF NOT EXISTS provider_rows ("
    "key TEXT PRIMARY KEY, stored_at REAL NOT NULL, usable_until REAL NOT NULL, body BLOB NOT NULL)"
)


class ProvisionalRows(list):
    """Rows good enough to show whose provider could not finish the job.

    They are kept as already stale: served, and asked for again next time.
    """


class Request(NamedTuple):
    provider: str
    key: str
    fetch: Callable[[], Rows]


class Answer(NamedTuple):
    """What is known about one request right now."""

    #: The provider's rows, private to the caller; None while nothing is known.
    rows: Optional[Rows]
    #: The request bringing them, when one runs. `rows_from` reads its result.
    running: Optional[Future] = None
    #: Why nothing is known and nothing runs.
    error: str = ""


class _Entry(NamedTuple):
    stored_at: float
    text: str


def request_key(provider: str, query: str, *scope: object) -> str:
    """The identity of one question, unreadable on disk.

    `scope` is whatever else changes the answer: how many rows are asked for, or
    the relay the request leaves through. Accents are kept, because a provider
    may answer `si` and `sí` differently; case and spacing are not.
    """
    parts = json.dumps([_ROWS_VERSION, provider, normalize_text(query), *scope])
    return hashlib.sha256(parts.encode()).hexdigest()


def rows_from(running: Future) -> Rows:
    """A caller's own copy of what a finished request brought, or its error."""
    return json.loads(running.result())


def detached(fn: Callable[[], Any]) -> Future:
    """Run `fn` on a thread of its own that never delays the engine's exit."""
    future: Future = Future()

    def run() -> None:
        try:
            result = fn()
        except BaseException as exc:  # noqa: BLE001 - handed to whoever waits
            future.set_exception(exc)
        else:
            future.set_result(result)

    threading.Thread(target=run, name="catalog-search", daemon=True).start()
    return future


class _Disk:
    """The SQLite file. Every method runs on a native thread.

    One connection reads and another writes, so in WAL mode a write held up by
    a busy disk does not hold up a search. Nothing is synced: after a power cut
    the worst case is a damaged file, which is rebuilt, or a damaged row, which
    its checksum gives away.
    """

    def __init__(self, path: Path) -> None:
        self.path = path
        self._read_lock, self._write_lock = native_lock(), native_lock()
        self._reader: Optional[sqlite3.Connection] = None
        self._writer: Optional[sqlite3.Connection] = None
        self._writes = 0
        self._damaged = self._closed = False

    def read(self, keys: list[str]) -> tuple[list[tuple[str, _Entry]], bool]:
        """The usable rows stored under `keys`, and whether the file is damaged."""
        found: list[tuple[str, _Entry]] = []
        with self._read_lock:
            if self._closed or self._damaged or not self.path.exists():
                return found, False
            try:
                if self._reader is None:
                    self._reader = sqlite3.connect(self.path, timeout=0.2, check_same_thread=False)
                rows = self._reader.execute(
                    f"SELECT key, stored_at, body FROM provider_rows WHERE key IN ({','.join('?' * len(keys))}) "
                    "AND usable_until > ?", (*keys, time.time()),
                ).fetchall()
            except sqlite3.OperationalError as exc:
                # Locked, unreadable or without its table yet: ask the providers.
                logger.debug("Provider rows could not be read: %s", exc)
                self._close_reader()
                return found, False
            except sqlite3.DatabaseError as exc:
                logger.warning("The provider row cache is damaged and will be rebuilt: %s", exc)
                self._close_reader()
                self._damaged = True
                return found, True
        for key, stored_at, body in rows:
            try:
                found.append((key, _Entry(float(stored_at), zlib.decompress(body).decode("utf-8", "surrogatepass"))))
            except (zlib.error, UnicodeDecodeError, TypeError, ValueError):
                continue  # one damaged row; its next answer overwrites it
        return found, False

    def write(self, key: str, entry: _Entry, usable_until: float) -> None:
        body = zlib.compress(entry.text.encode("utf-8", "surrogatepass"), 1)
        with self._write_lock:
            if self._closed:
                return
            for attempt in range(2):
                try:
                    if self._damaged:
                        self._discard()
                    db = self._open_writer()
                    with db:
                        db.execute("INSERT OR REPLACE INTO provider_rows VALUES (?, ?, ?, ?)",
                                   (key, entry.stored_at, usable_until, body))
                        if self._writes % _TRIM_EVERY == 0:
                            self._trim(db)
                    self._writes += 1
                    return
                except (sqlite3.OperationalError, OSError) as exc:
                    logger.info("Provider rows could not be stored: %s", exc)
                    self._close_writer()
                    return
                except sqlite3.DatabaseError as exc:
                    logger.warning("The provider row cache is damaged and will be rebuilt: %s", exc)
                    self._damaged = True

    def rebuild(self) -> None:
        with self._write_lock:
            if self._closed or not self._damaged:
                return
            try:
                self._discard()
            except OSError as exc:
                logger.info("The damaged provider row cache could not be removed: %s", exc)

    def wipe(self) -> None:
        with self._write_lock:
            self._discard()

    def close(self) -> None:
        with self._write_lock:
            self._closed = True
            self._close_writer()
            with self._read_lock:
                self._close_reader()

    def _open_writer(self) -> sqlite3.Connection:
        if self._writer is None:
            self.path.parent.mkdir(parents=True, exist_ok=True)
            db = sqlite3.connect(self.path, timeout=2, check_same_thread=False)
            try:
                self.path.chmod(0o600)
                try:
                    db.execute("PRAGMA journal_mode=WAL")
                except sqlite3.OperationalError:
                    pass  # a file system without shared memory: writers then block readers
                db.execute("PRAGMA synchronous=OFF")
                db.execute(_SCHEMA)
                db.commit()
            except BaseException:
                db.close()
                raise
            self._writer = db
        return self._writer

    @staticmethod
    def _trim(db: sqlite3.Connection) -> None:
        """Drop what can no longer be served, then the oldest over either bound."""
        db.execute("DELETE FROM provider_rows WHERE usable_until <= ?", (time.time(),))
        db.execute(
            "DELETE FROM provider_rows WHERE key IN (SELECT key FROM ("
            "SELECT key, ROW_NUMBER() OVER newest AS position, SUM(LENGTH(body)) OVER newest AS bytes "
            "FROM provider_rows WINDOW newest AS (ORDER BY stored_at DESC, key ROWS UNBOUNDED PRECEDING)"
            ") WHERE position > ? OR bytes > ?)", (_DISK_ROWS, _DISK_BYTES),
        )

    def _discard(self) -> None:
        self._close_writer()
        with self._read_lock:
            self._close_reader()
            for suffix in ("", "-wal", "-shm"):
                self.path.with_name(self.path.name + suffix).unlink(missing_ok=True)
            self._damaged = False

    def _close_reader(self) -> None:
        if self._reader is not None:
            self._reader.close()
            self._reader = None

    def _close_writer(self) -> None:
        if self._writer is not None:
            self._writer.close()
            self._writer = None


class ProviderRows:
    """The rows of one station: memory in front, the file behind."""

    def __init__(self, path: Path) -> None:
        self.path = path
        self._disk = _Disk(path)
        self._lock = threading.Lock()
        self._memory: OrderedDict[str, _Entry] = OrderedDict()
        self._chars = 0
        #: Questions not worth asking again yet, with the error or "" for empty.
        self._held: OrderedDict[str, tuple[float, str]] = OrderedDict()
        self._running: dict[str, Future] = {}
        self._load: dict[str, int] = {}

    def ask(self, requests: Iterable[Request], *, start: bool = True) -> dict[str, Answer]:
        """What is known for each request, by provider, without waiting for any.

        Whatever is missing or stale starts being fetched, or is joined when it
        already is. Without `start` nothing new is asked of any provider.
        """
        wanted = list(requests)
        with self._lock:
            unknown = [r.key for r in wanted if r.key not in self._memory and r.key not in self._running]
        if unknown:
            stored, damaged = off_loop(self._disk.read, unknown)
            if damaged:
                write_behind(self._disk.rebuild)
            with self._lock:
                for key, entry in stored:
                    # A request may have finished while the disk was read.
                    if key not in self._memory:
                        self._remember(key, entry)
        return {request.provider: self._answer(request, start) for request in wanted}

    def clear(self) -> None:
        """Forget every row, in memory and on disk."""
        with self._lock:
            self._memory.clear()
            self._held.clear()
            self._chars = 0
        off_loop(self._disk.wipe)

    def close(self) -> None:
        self._disk.close()

    def _answer(self, request: Request, start: bool) -> Answer:
        now = time.time()
        life = LIFETIMES[request.provider]
        with self._lock:
            entry = self._memory.get(request.key)
            if entry is not None and not (-_CLOCK_SKEW_SEC <= now - entry.stored_at < life.usable):
                self._drop(request.key)
                entry = None
            if entry is not None:
                self._memory.move_to_end(request.key)
            held = self._held.get(request.key)
            if held is not None and held[0] <= now:
                del self._held[request.key]
                held = None
            running, error = self._running.get(request.key), ""
            if running is None and held is not None:
                error = held[1]
            elif running is None and (entry is None or now - entry.stored_at >= life.fresh):
                running = self._start(request) if start else None
                if running is None:
                    error = "too many requests are already waiting" if start else "pending"
        if entry is not None:
            return Answer(json.loads(entry.text), running)
        if running is None and not error:
            return Answer([])
        return Answer(None, running, error)

    def _start(self, request: Request) -> Optional[Future]:
        provider = request.provider
        if self._load.get(provider, 0) >= _MAX_RUNNING.get(provider, _MAX_RUNNING_DEFAULT):
            return None
        # An empty context: the request serves everyone who joins it, so neither
        # the account nor the cancellable work of whoever came first owns it.
        running = detached(lambda: Context().run(self._fetch, request))
        self._load[provider] = self._load.get(provider, 0) + 1
        self._running[request.key] = running
        return running

    def _fetch(self, request: Request) -> str:
        """Ask the provider, and keep the answer before anyone is told of it."""
        text, error, provisional = "", "", False
        try:
            rows = request.fetch()
            provisional = isinstance(rows, ProvisionalRows)
            text = json.dumps(rows, ensure_ascii=False, separators=(",", ":"))
            return text
        except BaseException as exc:
            error = sanitize_cli_message(str(exc)) or type(exc).__name__
            logger.info("Catalog provider %s failed: %s", request.provider, error)
            raise
        finally:
            now = time.time()
            life = LIFETIMES[request.provider]
            entry = None
            with self._lock:
                self._running.pop(request.key, None)
                self._load[request.provider] -= 1
                if error or not text or text == "[]":
                    self._hold(request.key, now + (FAILURE_SEC if error else EMPTY_SEC), error)
                else:
                    self._held.pop(request.key, None)
                    entry = _Entry(now - life.fresh if provisional else now, text)
                    if provisional:  # better rows exist, but not this very second
                        self._hold(request.key, now + FAILURE_SEC, "")
                    self._remember(request.key, entry)
            if entry is not None:
                write_behind(self._disk.write, request.key, entry, entry.stored_at + life.usable)

    def _hold(self, key: str, until: float, error: str) -> None:
        self._held.pop(key, None)
        self._held[key] = (until, error)
        while len(self._held) > _HELD_ENTRIES:
            self._held.popitem(last=False)

    def _remember(self, key: str, entry: _Entry) -> None:
        self._drop(key)
        self._memory[key] = entry
        self._chars += len(entry.text)
        while len(self._memory) > _MEMORY_ENTRIES or self._chars > _MEMORY_CHARS:
            self._drop(next(iter(self._memory)))

    def _drop(self, key: str) -> None:
        entry = self._memory.pop(key, None)
        if entry is not None:
            self._chars -= len(entry.text)


_store: Optional[ProviderRows] = None
_store_lock = threading.Lock()


def store() -> ProviderRows:
    """The rows of the station this process runs, one file per cache directory."""
    global _store
    path = get_cache_dir() / "catalog-search.sqlite3"
    with _store_lock:
        if _store is None or _store.path != path:
            if _store is not None:
                _store.close()
            _store = ProviderRows(path)
        return _store


def ask(requests: Iterable[Request], *, start: bool = True) -> Mapping[str, Answer]:
    return store().ask(requests, start=start)
