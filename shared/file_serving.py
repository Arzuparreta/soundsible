"""Sending files without making every listener wait for the disk.

gevent's WSGI server has no file wrapper of its own, so Werkzeug reads a file
it serves in 8 KiB pieces, on the loop. From a sleeping or busy hard drive one
of those reads takes a second, and for that second the station answers nobody.
"""

from __future__ import annotations

import io
from typing import IO

from werkzeug.wsgi import FileWrapper

from shared.cooperative import off_loop, on_loop

#: Twice what the kernel reads ahead by default. One hop to a thread and back
#: costs some 60 µs, so a song is sent with fewer of them than it has seconds.
BLOCK = 256 * 1024


class OffLoopFile(FileWrapper):
    """The `wsgi.file_wrapper` of every request; see `use_for`."""

    def __init__(self, file: IO[bytes], buffer_size: int = 0) -> None:
        super().__init__(file, max(buffer_size, BLOCK))

    def __next__(self) -> bytes:
        # A picture just drawn is sent from memory: no disk, so no thread.
        in_memory = isinstance(self.file, io.BytesIO)
        data = (self.file.read(self.buffer_size) if in_memory
                else off_loop(self.file.read, self.buffer_size))
        if data:
            return data
        raise StopIteration


def use_for(environ: dict) -> None:
    """Make `send_file` read this request's file away from the loop."""
    environ.setdefault("wsgi.file_wrapper", OffLoopFile)


def _touch(path: str, start: int) -> None:
    with open(path, "rb") as file:
        file.seek(start)
        file.read(BLOCK)


def prime(path, start: int = 0) -> None:
    """Have the system fetch a file's record and first bytes into memory.

    Everything the loop then does with it — `exists`, `stat`, `open` — is
    answered from there. A file that cannot be read says so where it is opened.
    """
    if on_loop():
        try:
            off_loop(_touch, path, start)
        except (OSError, OverflowError, ValueError):
            pass
