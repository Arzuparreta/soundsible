"""The station's process model: one cooperative gevent loop, and its watchdog.

The engine serves every request from a single gevent hub in the main thread.
Two rules follow from that, and both are enforced here rather than at each
call site.

No multi-threaded native pool may live in this process. gevent starts every
subprocess with a real `os.fork()`, and `fork()` runs the `pthread_atfork`
handlers of the libraries loaded in the process. OpenBLAS's handler deadlocks
when another thread is inside a multi-threaded BLAS call: the forking thread
— the hub — never returns, holding the GIL, while one OpenBLAS thread spins.
Measured on 2026-10-28 with a gevent fork loop beside three threads running
NumPy matrix products: three hangs in three runs within 20 seconds, none in
three runs of ~13,000 forks each once OpenBLAS has one thread. Heavy numerical
work belongs in its own process (see `shared.main.dj.worker`); the limit below keeps
any NumPy left in this process single-threaded.

A stalled loop must end the process. The station is unreachable while the hub
does not run, yet the process stays alive, so a service manager never restarts
it. `start_loop_watchdog` re-arms `faulthandler`'s timer from the hub; the
timer runs on its own C thread and needs no GIL, so it fires even when the hub
is stuck inside native code. It writes every thread's stack to stderr and exits
with status 1, which `Restart=on-failure` (systemd) or a container restart
policy turns into a fresh engine.
"""

from __future__ import annotations

import atexit
import faulthandler
import logging
import os
import sys

logger = logging.getLogger(__name__)

#: How long the loop may go without running before the process exits. A
#: request loop blocked this long is already a station no client can reach.
STALL_EXIT_SECONDS = 60.0
_REARM_SECONDS = 5.0

_watchdog = None

#: The hub that serves every request, for threads that must reach it.
_loop_hub = None


def patch_process() -> None:
    """Make this process cooperative. Call before importing anything else.

    The thread limit must be in the environment before NumPy loads OpenBLAS,
    and gevent must patch before the server's modules import socket or
    threading.

    The hub is created here, while this is the only thread. Creating one
    resolves gevent's configuration through imports, whose locks are gevent
    locks by then: two threads each creating their first hub at once deadlock
    or fail with a half-imported module.
    """
    global _loop_hub
    os.environ["OPENBLAS_NUM_THREADS"] = "1"
    from gevent import get_hub, monkey

    monkey.patch_all()
    _loop_hub = get_hub()


def is_cooperative() -> bool:
    """Whether every request of this process runs on one gevent loop."""
    monkey = sys.modules.get("gevent.monkey")
    return monkey is not None and monkey.is_module_patched("threading")


_native_state = None


def _native() -> object:
    """Attributes of the real thread this runs on, not of its greenlet."""
    global _native_state
    if _native_state is None:
        from gevent import monkey

        _native_state = monkey.get_original("_thread", "_local")()
    return _native_state


def _run_away(fn, args, kwargs):
    _native().away = True
    return fn(*args, **kwargs)


def on_loop() -> bool:
    """Whether what this code does here holds every other request meanwhile."""
    return is_cooperative() and not getattr(_native(), "away", False)


def off_loop(fn, *args, **kwargs):
    """Run blocking work on a native thread when the engine serves under gevent.

    Under `patch_process` a `ThreadPoolExecutor` worker is a greenlet on the
    hub, not a thread. File reads and SQLite statements never yield, so work
    that reads a network share or writes a large transaction holds every
    request — and the watchdog — while it runs (#492). gevent's native pool
    runs it on a real thread; the GIL is released around file I/O and SQLite
    calls, and the caller's greenlet waits without blocking the loop.

    The caller waits for the work even when it is interrupted, then re-raises
    the interruption: the work may hold a pooled connection or an open
    transaction that must not be handed back while a thread still uses it.

    `fn` must not use gevent primitives or greenlet-local state, which belong
    to the hub's thread. Outside a cooperative process, or when the caller is
    already on a native thread, it runs where called.
    """
    if not on_loop():
        return fn(*args, **kwargs)
    from gevent import get_hub

    result = get_hub().threadpool.spawn(_run_away, fn, args, kwargs)
    interrupted = None
    while not result.ready():
        try:
            result.wait()
        except BaseException as exc:  # noqa: BLE001 - re-raised once the work has finished
            interrupted = interrupted or exc
    if interrupted is not None:
        raise interrupted
    return result.get()


def native_lock():
    """A lock native threads can take.

    `threading.Lock` is a gevent lock once the process is patched, and a gevent
    lock belongs to one hub: work handed to `off_loop` or `write_behind` must
    not touch it. Hold this one only for short, purely local sections, because a
    greenlet waiting for it blocks the loop.
    """
    if is_cooperative():
        from gevent import monkey

        return monkey.get_original("_thread", "allocate_lock")()
    import threading

    return threading.Lock()


#: Writes waiting for the disk before new ones are refused. A disk this far
#: behind is not catching up, and what is queued here is always something the
#: engine can live without (see `write_behind`).
_WRITE_BEHIND_MAX = 512
_pending_writes = None
_write_loop_running = False
_dropped_writes = 0
_write_atexit_registered = False


def _report_failed_write(name, error) -> None:
    logger.warning("Deferred write %s failed", name, exc_info=error)


def _write_loop(pending, hub) -> None:
    global _write_loop_running
    from gevent import spawn

    _native().away = True
    try:
        while True:
            fn, args, kwargs = pending.get()
            try:
                fn(*args, **kwargs)
            except Exception as exc:
                # Logging takes gevent locks, which this thread must not touch.
                hub.loop.run_callback_threadsafe(spawn, _report_failed_write, getattr(fn, "__qualname__", fn), exc)
    finally:
        _write_loop_running = False


def _ensure_write_loop() -> None:
    global _pending_writes, _loop_hub, _write_loop_running, _write_atexit_registered
    # The C queue and thread start, not gevent's: `put` never waits, and the
    # loop below runs on a thread of its own rather than as a greenlet.
    from _queue import SimpleQueue
    from gevent import get_hub, monkey

    if _loop_hub is None:  # Patched by someone other than `patch_process`.
        _loop_hub = get_hub()
    if _pending_writes is None:
        _pending_writes = SimpleQueue()
    if not _write_loop_running:
        _write_loop_running = True
        try:
            monkey.get_original("_thread", "start_new_thread")(_write_loop, (_pending_writes, _loop_hub))
        except BaseException:
            _write_loop_running = False
            raise
    if not _write_atexit_registered:
        _write_atexit_registered = True
        atexit.register(flush_writes, 5.0)


def write_behind_stats() -> dict[str, object]:
    """Current depth and liveness of the deferred-write queue for /api/health."""
    return {
        "active": bool(_write_loop_running),
        "queued": _pending_writes.qsize() if _pending_writes is not None else 0,
        "max_queued": _WRITE_BEHIND_MAX,
        "dropped": _dropped_writes,
    }


def write_behind(fn, *args, **kwargs) -> bool:
    """Hand a write nobody is waiting for to one native thread, in order.

    A commit or an `fsync` returns when the disk does. Measured on a station
    whose volumes sit on a busy hard drive, that is 0.6 s at the median, and on
    the loop every listener waits for it (docs/internal/performance/
    fast-resolution.md). Use this for writes that improve a later answer but
    decide nothing in this one: telemetry, observed artwork, cache bookkeeping.
    Anything the caller must know succeeded goes through `off_loop` instead.

    The same rules as `off_loop` apply to `fn`: no gevent primitives and no
    bound user, so resolve paths and accounts before calling. Outside a
    cooperative process the write happens here and now, and its error is the
    caller's. Returns False when the write was dropped because too many were
    already waiting.
    """
    global _dropped_writes
    if not is_cooperative():
        fn(*args, **kwargs)
        return True
    _ensure_write_loop()
    if _pending_writes.qsize() >= _WRITE_BEHIND_MAX:
        _dropped_writes += 1
        logger.warning("Dropped a deferred write: %d are already waiting for the disk", _WRITE_BEHIND_MAX)
        return False
    _pending_writes.put((fn, args, kwargs))
    return True


def flush_writes(timeout: float = 5.0) -> bool:
    """Wait until every write handed to `write_behind` so far has been made."""
    if _pending_writes is None or not _write_loop_running or not is_cooperative():
        return True
    reached = native_lock()
    reached.acquire()
    _pending_writes.put((reached.release, (), {}))
    return off_loop(reached.acquire, True, timeout)


def start_loop_watchdog(stall_seconds: float = STALL_EXIT_SECONDS, *, rearm_seconds: float = _REARM_SECONDS) -> None:
    """Exit with status 1 once the cooperative loop has not run for `stall_seconds`.

    Does nothing in a process that is not cooperative: its threads are real,
    and no single loop carries every request.
    """
    global _watchdog
    if not is_cooperative() or _watchdog is not None:
        return
    import gevent

    def rearm() -> None:
        while True:
            faulthandler.dump_traceback_later(stall_seconds, exit=True, file=sys.stderr)
            gevent.sleep(rearm_seconds)

    _watchdog = gevent.spawn(rearm)


def stop_loop_watchdog() -> None:
    """Disarm before a deliberate shutdown, which may legitimately take a while."""
    global _watchdog
    if _watchdog is not None:
        _watchdog.kill(block=False)
        _watchdog = None
    faulthandler.cancel_dump_traceback_later()
