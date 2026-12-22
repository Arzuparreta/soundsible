"""Image work isolated from the loop, in one lazy child per kind of work.

A child runs several jobs at once on threads: Pillow releases the GIL while it
decodes, resizes and encodes, so one interpreter uses several cores for the
memory of one. The parent decides how many, in what order, and for how long.

Each message is one line of JSON, followed by as many raw bytes as it
announces. Pictures travel through the pipes, never through temporary files.
The parent supervises the entire job. A thread cannot be killed, so a child
with a job that outlived its deadline takes no more work and is killed as soon
as the others it carries have finished, at once when there are none.
"""
import atexit
from contextlib import contextmanager
import io
from itertools import count
import json
import logging
import os
from pathlib import Path
import queue
import subprocess
import sys
import threading
import time

from shared.media.artwork_flow import Interrupted, Lanes

log = logging.getLogger(__name__)

FROZEN_FLAG = '--artwork-worker'
TIMEOUT = 30
HTTP_TIMEOUT = 15
#: Starting a child costs a fifth of a second before the first cover appears, so
#: one outlives the pauses of somebody browsing.
IDLE_SECONDS = 300
MAX_LINE = 4096
#: Pictures above this decode one at a time in a child: two at the permitted
#: maximum would need a quarter of a small board's memory.
LARGE_PIXELS = 4_000_000


def _transform_lanes():
    """Half the cores, so drawing a page of covers leaves room to play music."""
    try:
        cores = len(os.sched_getaffinity(0))
    except (AttributeError, OSError):
        cores = os.cpu_count() or 1
    return max(1, min(4, cores // 2))


class ImageRejected(OSError):
    """The child answered, and refused the picture or the address."""


class _ChildGone(OSError):
    """The child ended before it answered."""


# --- The work itself, in the child or in a process without a loop -------------


def _read(source):
    return source if isinstance(source, bytes) else Path(source).read_bytes()


def transform(source, outputs):
    """One JPEG for each `(size, square)`, from a single decode."""
    from shared.media.artwork import open_image
    from PIL import Image
    drawn, whole = [], None
    with open_image(_read(source)) as original:
        for index, (size, square) in enumerate(outputs):
            unscaled = not square and size >= max(original.size)
            if unscaled and whole:
                drawn.append(whole)  # Neither size enlarges it: one encoding serves both.
                continue
            image = original
            if square:
                edge = min(image.size)
                left, top = (image.width - edge) // 2, (image.height - edge) // 2
                image = image.crop((left, top, left + edge, top + edge))
            elif index + 1 < len(outputs):
                image = image.copy()  # `thumbnail` shrinks in place.
            try:
                image.thumbnail((size, size), Image.Resampling.LANCZOS)
                output = io.BytesIO()
                image.save(output, 'JPEG', quality=90, optimize=True)
                drawn.append(output.getvalue())
                whole = drawn[-1] if unscaled else whole
            finally:
                if image is not original:
                    image.close()
    return drawn


def inspect_image(data):
    from shared.media.artwork import open_image
    from PIL import Image
    with open_image(data) as image:
        width, height = image.size
    with Image.open(io.BytesIO(data)) as image:
        return {'width': width, 'height': height, 'format': image.format}


# --- The parent's side ---------------------------------------------------------


class _Job:
    __slots__ = ('identifier', 'done', 'reply', 'body', 'error', 'shared')

    def __init__(self, identifier):
        self.identifier, self.done = identifier, threading.Event()
        self.reply, self.body, self.error, self.shared = None, b'', None, False


class _Child:
    """One interpreter, its pipes and the jobs it carries."""

    def __init__(self, command):
        # One malloc arena per thread would keep each lane's largest picture.
        env = {**os.environ, 'PYTHONPATH': str(Path(__file__).resolve().parents[2]),
               'OPENBLAS_NUM_THREADS': '1', 'MALLOC_ARENA_MAX': '2'}
        self.process = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=env)
        self.guard = threading.Lock()
        self.jobs = {}
        self.condemned = self.gone = False
        self.outbox = queue.Queue()
        self.reader = threading.Thread(target=self._receive, name='image-replies', daemon=True)
        # Writing on its own thread keeps a child that stopped reading from
        # holding the caller past its deadline.
        self.sender = threading.Thread(target=self._send, name='image-requests', daemon=True)
        self.reader.start()
        self.sender.start()

    def start(self, job, parts):
        with self.guard:
            if self.gone:
                raise _ChildGone('Artwork worker ended')
            self.jobs[job.identifier] = job
            if len(self.jobs) > 1:
                for other in self.jobs.values():
                    other.shared = True
        self.outbox.put(parts)

    def finish(self, job):
        """Forget a job; whether the child carries no others."""
        with self.guard:
            self.jobs.pop(job.identifier, None)
            return not self.jobs

    def _send(self):
        try:
            while (parts := self.outbox.get()) is not None:
                for part in parts:
                    self.process.stdin.write(part)
                self.process.stdin.flush()
        except (OSError, ValueError):
            pass  # The reader notices the end and answers for every job.

    def _receive(self):
        from shared.media.artwork import MAX_BYTES
        try:
            while True:
                line = self.process.stdout.readline(MAX_LINE + 1)
                if not line or len(line) > MAX_LINE:
                    return
                reply = json.loads(line)
                size = reply.get('bytes', 0)
                if not isinstance(reply.get('id'), int) or not isinstance(size, int) or not 0 <= size <= MAX_BYTES:
                    return
                body = self.process.stdout.read(size) if size else b''
                if len(body) != size:
                    return
                with self.guard:
                    job = self.jobs.get(reply['id'])
                if job:  # Otherwise its caller has already given up.
                    job.reply, job.body = reply, body
                    job.done.set()
        except (OSError, ValueError, AttributeError):
            pass
        finally:
            with self.guard:
                self.gone = True
                jobs = [job for job in self.jobs.values() if not job.done.is_set()]
            for job in jobs:
                job.error = _ChildGone('Artwork worker failed')
                job.done.set()

    def stop(self):
        try:
            self.process.kill()
        except OSError:
            pass
        self.process.wait(timeout=5)
        self.outbox.put(None)
        for thread, pipe in ((self.sender, self.process.stdin), (self.reader, self.process.stdout)):
            thread.join(timeout=1)
            if thread.is_alive():
                log.warning('Artwork worker pipe %s did not close', thread.name)
                continue
            try:
                pipe.close()
            except OSError:
                pass  # Closing flushes what the dead child never read.


class ImageProcess:
    def __init__(self, command=None, timeout=TIMEOUT, idle=IDLE_SECONDS, lanes=1, per_key=None):
        self.command, self.timeout, self.idle = command, timeout, idle
        self.lanes, self._suspects = Lanes(lanes, per_key=per_key), Lanes(1)
        self.lock = threading.Lock()
        self.child = None
        self.timer = None
        self.generation = 0
        self._identifiers = count(1)

    @property
    def process(self):
        return self.child.process if self.child else None

    def transform(self, source, outputs, *, deadline=None, background=False):
        """JPEGs of a picture (its path or its bytes), one per `(size, square)`."""
        reply, body = self._run('transform', source, deadline, background=background,
                                outputs=[[size, bool(square)] for size, square in outputs])
        sizes = reply.get('sizes')
        if not isinstance(sizes, list) or len(sizes) != len(outputs) or sum(sizes) != len(body):
            raise OSError('Artwork worker failed')
        drawn, offset = [], 0
        for size in sizes:
            drawn.append(body[offset:offset + size])
            offset += size
        return drawn

    def inspect(self, data, *, deadline=None, background=False):
        return self._run('inspect', data, deadline, background=background)[0]['image']

    def fetch(self, url, *, video_id=None, deadline=None, stop=None, background=False, host=None):
        """A public image: its HTTP status, `Retry-After`, and bytes when it is a 200."""
        reply, body = self._run('fetch', url, deadline, stop=stop, background=background, key=host,
                                video_id=video_id)
        return {**reply['http'], 'data': body}

    def _run(self, operation, source, deadline, *, stop=None, background=False, key=None, **fields):
        deadline = min(deadline or float('inf'), time.monotonic() + self.timeout)

        def check():
            from shared.process_runner import check_cancelled
            check_cancelled()
            if stop and stop.is_set():
                raise Interrupted('Artwork worker cancelled')

        inline = isinstance(source, bytes)
        with self.lanes.turn(deadline, background=background, key=key, check=check):
            check()
            job = _Job(next(self._identifiers))
            request = {'id': job.identifier, 'operation': operation, **fields,
                       'timeout': max(.1, deadline - time.monotonic()),
                       **({'bytes': len(source)} if inline else {'source': str(source)})}
            line = (json.dumps(request) + '\n').encode()
            if len(line) > MAX_LINE:
                raise OSError('Artwork request exceeds protocol limit')
            parts = [line, source] if inline else [line]
            try:
                reply = self._exchange(job, parts, deadline, check)
            except _ChildGone:
                if not job.shared:
                    raise
                # One of the jobs in that child brought it down, and nothing says
                # which. Each gets one more try in a child of its own, in turn.
                with self._suspects.turn(deadline, background=background, check=check):
                    job = _Job(job.identifier)
                    reply = self._exchange(job, parts, deadline, check, alone=True)
        if not reply.get('ok'):
            raise ImageRejected('Artwork worker refused it: ' + str(reply.get('error')))
        return reply, job.body

    def _exchange(self, job, parts, deadline, check, *, alone=False):
        child = self._carrier(job, parts, alone)
        answered = False
        try:
            while not job.done.is_set():
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise Interrupted('Artwork worker deadline exceeded')
                job.done.wait(min(.1, remaining))
                check()
            if job.error:
                raise job.error
            answered = True
            return job.reply
        finally:
            self._release(child, job, answered)

    def _start(self):
        return _Child(self.command or (
            [sys.executable, FROZEN_FLAG] if getattr(sys, 'frozen', False)
            else [sys.executable, '-m', 'shared.media.artwork_worker']))

    def _carrier(self, job, parts, alone):
        """Hand a job to the current child, starting one when there is none fit."""
        if alone:
            child = self._start()
            child.condemned = True  # It ends with this job.
            child.start(job, parts)
            return child
        with self.lock:
            self.generation += 1
            if self.timer:
                self.timer.cancel()
                self.timer = None
            if self.child and (self.child.gone or self.child.process.poll() is not None):
                self._retire(self.child)
            if self.child is None:
                self.child = self._start()
            self.child.start(job, parts)
            return self.child

    def _release(self, child, job, answered):
        with self.lock:
            idle = child.finish(job)
            if not answered:
                self._retire(child, stop=idle)
            elif child.condemned and idle:
                child.stop()
            elif child is self.child and idle:
                self.timer = threading.Timer(self.idle, self._idle_close, (self.generation,))
                self.timer.daemon = True
                self.timer.start()

    def _retire(self, child, stop=True):
        """Give a child no more work; it ends now or after the jobs it carries."""
        child.condemned = True
        if child is self.child:
            self.child = None
        if stop:
            child.stop()

    def _idle_close(self, generation):
        with self.lock:
            if generation == self.generation and self.child:
                self._retire(self.child)

    def close(self):
        with self.lock:
            self.generation += 1
            if self.timer:
                self.timer.cancel()
                self.timer = None
            if self.child:
                self._retire(self.child)


worker = ImageProcess(lanes=_transform_lanes())
# Its own child: a slow or stuck download never takes a transform down with it.
http_worker = ImageProcess(timeout=HTTP_TIMEOUT, lanes=4, per_key=2)
atexit.register(worker.close)
atexit.register(http_worker.close)


def _isolated():
    # CLI utilities with ordinary threads do not own the HTTP hub. Preserve
    # their low startup cost; production boot always patches before imports.
    from gevent import monkey
    return monkey.is_module_patched('socket')


def draw(source, outputs, *, deadline=None, background=False):
    """JPEGs of a picture (its path or its bytes), one per `(size, square)`."""
    if _isolated():
        return worker.transform(source, outputs, deadline=deadline, background=background)
    try:
        return transform(source, outputs)
    except Exception as exc:
        raise ImageRejected(f'Artwork refused: {type(exc).__name__}') from exc


def image_info(data, *, background=False):
    # The byte limit is checked before any copy or decode, including CLI.
    from shared.media.artwork import MAX_BYTES
    if len(data) > MAX_BYTES:
        raise ValueError('Artwork exceeds byte limit')
    if _isolated():
        return worker.inspect(data, background=background)
    return inspect_image(data)


# --- The child's side ------------------------------------------------------------


class _Watchdog:
    """Ends an orphan stuck in native code. A living parent acts first."""

    def __init__(self):
        self.guard, self.deadlines = threading.Lock(), {}

    def _arm(self):
        import faulthandler
        if self.deadlines:
            latest = max(self.deadlines.values()) - time.monotonic()
            faulthandler.dump_traceback_later(max(.1, latest), exit=True)
        else:
            faulthandler.cancel_dump_traceback_later()

    @contextmanager
    def job(self, seconds):
        token = object()
        with self.guard:
            self.deadlines[token] = time.monotonic() + min(TIMEOUT, seconds)
            self._arm()
        try:
            yield
        finally:
            with self.guard:
                del self.deadlines[token]
                self._arm()


_large = threading.Lock()


@contextmanager
def _room(data):
    """Hold the one place for a large picture while it is decoded."""
    from PIL import Image
    with Image.open(io.BytesIO(data)) as image:
        large = image.width * image.height > LARGE_PIXELS
    if not large:
        yield
        return
    with _large:
        yield


def _perform(request, data):
    if request.get('operation') == 'fetch':
        from shared.media.artwork_http import fetch
        result, body = fetch(request['source'], request.get('video_id'))
        return {'http': result}, body
    data = data if data is not None else _read(request['source'])
    with _room(data):
        if request.get('operation') == 'inspect':
            return {'image': inspect_image(data)}, b''
        drawn = transform(data, request['outputs'])
        return {'sizes': [len(jpeg) for jpeg in drawn]}, b''.join(drawn)


def main():
    watchdog, writing = _Watchdog(), threading.Lock()
    source, target = sys.stdin.buffer, sys.stdout.buffer

    def serve(request, data):
        with watchdog.job(request.get('timeout', TIMEOUT)):
            try:
                reply, body = _perform(request, data)
                reply = {'ok': True, **reply}
            except Exception as exc:
                reply, body = {'ok': False, 'error': type(exc).__name__}, b''
        line = json.dumps({'id': request.get('id'), **reply, 'bytes': len(body)}) + '\n'
        with writing:
            target.write(line.encode())
            target.write(body)
            target.flush()

    while line := source.readline():
        request = json.loads(line)
        size = request.get('bytes')
        data = source.read(size) if size is not None else None
        # The parent bounds how many arrive together.
        threading.Thread(target=serve, args=(request, data), daemon=True).start()
    # Nobody is left to answer: do not wait for a download or a decode.
    os._exit(0)


if __name__ == '__main__':
    raise SystemExit(main())
