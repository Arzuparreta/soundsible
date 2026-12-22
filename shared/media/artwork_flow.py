"""How artwork work is let in: off the loop, in turn, and once per picture.

A screen of covers asks for dozens of pictures at the same moment. These three
pieces keep that from reaching the listener: file and index work leaves the
loop, a bounded number of jobs runs at once and the rest wait for a turn, and
requests for the same picture share one job.
"""
from __future__ import annotations

from bisect import insort
from collections import Counter
from concurrent.futures import CancelledError
from contextlib import contextmanager
from contextvars import copy_context
from itertools import count
import threading
import time

from shared.cooperative import off_loop, on_loop

#: gevent's native pool has ten threads for the whole engine. Artwork leaves
#: some free, so a slow disk under a page of covers cannot hold up the library.
_native = threading.BoundedSemaphore(6)


class Interrupted(OSError):
    """A deadline or a cancellation. It says nothing about the picture itself."""


class Full(Interrupted):
    """The job never started: its turn did not come in time."""


def off_hub(fn, *args, **kwargs):
    """`off_loop` with the caller's account bound, or here when already off the loop.

    The account is a context variable, so a copy of the context carries it to
    the native thread. Artwork is also written from inside library work that
    already runs on such a thread, which must not start a second hop.
    """
    if not on_loop():
        return fn(*args, **kwargs)
    with _native:
        return off_loop(copy_context().run, fn, *args, **kwargs)


class _Turn:
    __slots__ = ("order", "key", "granted")

    def __init__(self, order, key):
        self.order, self.key, self.granted = order, key, threading.Event()


class Lanes:
    """At most `lanes` jobs at once. Whoever finds them busy waits for a turn:
    interactive work first, then background work, each in order of arrival.

    `per_key` also bounds the jobs that share a key (a remote host), and lets
    the next job with another key pass."""

    def __init__(self, lanes: int, *, per_key: int | None = None, waiting: int = 256):
        self.lanes, self.per_key, self.waiting = lanes, per_key, waiting
        self._guard = threading.Lock()
        self._queue: list[_Turn] = []
        self._arrivals = count()
        self._busy = 0
        self._keys: Counter = Counter()

    def _fill(self) -> None:
        for turn in list(self._queue):
            if self._busy >= self.lanes:
                return
            if self.per_key and turn.key is not None and self._keys[turn.key] >= self.per_key:
                continue
            self._queue.remove(turn)
            self._busy += 1
            self._keys[turn.key] += 1
            turn.granted.set()

    def _leave(self, turn: _Turn) -> None:
        with self._guard:
            if turn.granted.is_set():
                self._busy -= 1
                self._keys[turn.key] -= 1
                if not self._keys[turn.key]:
                    del self._keys[turn.key]
                self._fill()
            else:
                self._queue.remove(turn)

    @contextmanager
    def turn(self, deadline: float, *, background: bool = False, key=None, check=None):
        """Hold a lane. Raises `Full` when none came free before `deadline`;
        `check` is called while waiting and may raise to give up."""
        with self._guard:
            if len(self._queue) >= self.waiting:
                raise Full("Artwork queue full")
            turn = _Turn((background, next(self._arrivals)), key)
            insort(self._queue, turn, key=lambda item: item.order)
            self._fill()
        try:
            while not turn.granted.is_set():
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise Full("Artwork queue deadline exceeded")
                turn.granted.wait(min(remaining, .1) if check else remaining)
                if check:
                    check()
            yield
        finally:
            self._leave(turn)


class _Flight:
    __slots__ = ("done", "value", "error")

    def __init__(self):
        self.done, self.value, self.error = threading.Event(), None, None


class Flights:
    """Callers who want the same thing at the same time share one attempt."""

    def __init__(self):
        self._guard = threading.Lock()
        self._active: dict = {}

    def run(self, key, produce, deadline: float):
        """`produce()`'s value or its error, from this caller or from the one
        already at it. An attempt that was interrupted answers for its own
        caller only: the next one waiting tries again."""
        while True:
            with self._guard:
                flight = self._active.get(key)
                leading = flight is None
                if leading:
                    flight = self._active[key] = _Flight()
            if leading:
                try:
                    flight.value = produce()
                    return flight.value
                except BaseException as exc:
                    flight.error = exc
                    raise
                finally:
                    with self._guard:
                        del self._active[key]
                    flight.done.set()
            if not flight.done.wait(max(0, deadline - time.monotonic())):
                raise Interrupted("Artwork deadline exceeded")
            if flight.error is None:
                return flight.value
            if isinstance(flight.error, Exception) and not isinstance(flight.error, (Interrupted, CancelledError)):
                raise flight.error
