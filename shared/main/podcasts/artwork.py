"""Remote artwork: fetched once from its publisher, kept as bounded JPEGs.

This draws podcast covers and every other remote picture the engine signs
(`/api/v1/media/image/<id>`: catalog covers, artists, preview thumbnails).

Show and episode artwork lives on whatever host a publisher picked. The engine
fetches it, never the page: some hosts refuse an image whose Referer names
another site (esRadio's s1.staticld.com answers 403), and browsers send that
Referer for CSS background images whatever the page's referrer policy says.

Hosts also label their images badly. Anchor's CDN calls a JPEG `image/jpg`,
COPE serves its show artwork as `application/octet-stream`. A browser draws
either, so the engine goes by the bytes and ignores the header.

The publisher's image is fetched once and redrawn as a JPEG of at most
`MASTER` pixels on a side, together with the size that was asked for, from one
decode. Every other size is drawn from that master, never fetched again, and a
size the picture does not reach is the master itself rather than a second
encoding of it. Masters and sizes are variants in the library's artwork cache
(`shared.media.artwork_variants`): one disk quota, one LRU, and decoding in the
isolated image worker, as for library covers. A variant older than `FRESH_SEC`
is drawn again, so artwork a publisher replaces at the same URL comes through.

A screen of search results asks for dozens of these at once, mostly from one
or two CDNs. Connections are pooled, a few downloads run at the same time, no
host gets all of them, and a host that asks for a pause gets it.
"""

from __future__ import annotations

import hashlib
import io
import logging
import time
from http.cookiejar import DefaultCookiePolicy
from typing import Dict, Iterator, Optional, Tuple
from urllib.parse import urljoin, urlsplit

import requests
from urllib3.exceptions import HTTPError
from requests.adapters import HTTPAdapter
from urllib3.util.retry import Retry

from shared.media.artwork import MAX_BYTES, SIZES
from shared.media.artwork_flow import Flights, Interrupted, Lanes
from shared.main.podcasts.rss import assert_safe_http_url

log = logging.getLogger(__name__)

TRANSFORM = "podcast-v1"
MASTER = SIZES[-1]
DEFAULT_SIZE = 640
FRESH_SEC = 30 * 24 * 3600
# A URL whose publisher has no usable image is not asked again for this long.
FAILURE_SEC = 15 * 60
_MAX_FAILURES = 1024
_MAX_REDIRECTS = 3
_DEADLINE_SEC = 30
# The longest a host's `Retry-After` is honoured, and what a host that sends
# none gets.
_MAX_PAUSE_SEC = 3600
# Downloads at once, and to one host. Each holds its place until the picture is
# drawn, so no more than this many undrawn images are in memory.
_FETCHES = Lanes(6, per_key=4)
_HEADERS = {"User-Agent": "SoundsiblePodcast/1.0", "Accept": "image/*"}
_RASTER = (b"\xff\xd8\xff", b"\x89PNG\r\n\x1a\n", b"GIF87a", b"GIF89a")

_failures: Dict[str, float] = {}
_paused: Dict[str, float] = {}
# The size of each master, which decides what sizes are worth drawing.
_shapes: Dict[str, Tuple[int, int]] = {}
_MAX_SHAPES = 4096
_masters = Flights()


def _pooled() -> requests.Session:
    session = requests.Session()
    session.cookies.set_policy(DefaultCookiePolicy(allowed_domains=[]))
    # One retry covers a kept connection the host had just closed. urllib3 must
    # not sleep on `Retry-After`: `_fetch` turns that into a pause for the host.
    retry = Retry(total=1, status=0, redirect=0, respect_retry_after_header=False)
    for scheme in ("https://", "http://"):
        session.mount(scheme, HTTPAdapter(pool_connections=16, pool_maxsize=4, max_retries=retry))
    return session


_http = _pooled()


class Unavailable(Exception):
    """The publisher has no usable image at this URL."""


class Paused(OSError):
    """The publisher's host asked for a pause."""

    def __init__(self, seconds: float):
        super().__init__(f"Artwork host paused for {seconds:.0f} s")
        self.seconds = seconds


def _is_image(head: bytes) -> bool:
    """Whether the first bytes are JPEG, PNG, GIF, WebP or ISO-BMFF (AVIF).
    The worker decides the rest; this stops an HTML error page early."""
    return (head.startswith(_RASTER)
            or head[:4] == b"RIFF" and head[8:12] == b"WEBP"
            or head[4:8] == b"ftyp")


def _host(url: str) -> str:
    return (urlsplit(url).hostname or "").lower()


def _check_pause(host: str) -> None:
    until = _paused.get(host, 0)
    if until > time.monotonic():
        raise Paused(until - time.monotonic())
    _paused.pop(host, None)


def _pause(host: str, retry_after: Optional[str]) -> None:
    from shared.media.artwork_sources import retry_delay

    seconds = min(retry_delay(retry_after), _MAX_PAUSE_SEC)
    _remember(_paused, host, time.monotonic() + seconds, _MAX_FAILURES)
    raise Paused(seconds)


def _arriving(resp) -> Iterator[bytes]:
    """The body, decoded, in the pieces it arrives in.

    `iter_content` waits until a piece is full, so a host that sends a byte now
    and then would hold its caller far past any deadline checked between pieces.
    """
    try:
        while chunk := resp.raw.read1(65536, decode_content=True):
            yield chunk
    except HTTPError as exc:  # what `iter_content` calls it
        raise requests.exceptions.ChunkedEncodingError(exc) from exc


def _fetch(url: str, deadline: float) -> bytes:
    """The image at `url`. Every redirect is checked like the first URL, so a
    feed cannot bounce the engine onto its own network."""
    for _ in range(_MAX_REDIRECTS + 1):
        try:
            assert_safe_http_url(url)
        except ValueError as exc:
            raise Unavailable(str(exc)) from exc
        _check_pause(_host(url))
        left = max(0.1, deadline - time.monotonic())
        with _http.get(url, headers=_HEADERS, stream=True, timeout=(min(5, left), min(20, left)),
                       allow_redirects=False) as resp:
            if resp.is_redirect:
                url = urljoin(url, resp.headers.get("Location", ""))
                continue
            if resp.status_code in (429, 503):
                _pause(_host(url), resp.headers.get("Retry-After"))
            if resp.status_code != 200:
                raise Unavailable(f"HTTP {resp.status_code}")
            size = resp.headers.get("Content-Length")
            if size is not None and (not size.isdigit() or int(size) > MAX_BYTES):
                raise Unavailable("Artwork exceeds byte limit")
            received, checked = io.BytesIO(), False
            for chunk in _arriving(resp):
                if received.tell() + len(chunk) > MAX_BYTES:
                    raise Unavailable("Artwork exceeds byte limit")
                received.write(chunk)
                if not checked and received.tell() >= 16:
                    checked = True
                    if not _is_image(received.getvalue()[:16]):
                        raise Unavailable("Not an image")
                if time.monotonic() >= deadline:
                    raise Interrupted("Artwork deadline exceeded")
            data = received.getvalue()
            if not _is_image(data[:16]):
                raise Unavailable("Not an image")
            return data
    raise Unavailable("Too many redirects")


def _cache():
    from shared.media.artwork import artwork_store

    return artwork_store().variants


def _name(digest: str, size: int, square: bool) -> str:
    return f"{digest}-{size}-{'square' if square else 'original'}-{TRANSFORM}.jpg"


def _worth(shape: Tuple[int, int], size: int, square: bool) -> Tuple[int, bool]:
    """The variant that answers a request without drawing a larger picture than
    there is: the master when it already fits."""
    square = square and shape[0] != shape[1]
    if not square and size >= max(shape):
        return MASTER, False
    if square:
        size = next(bucket for bucket in SIZES if bucket >= min(size, *shape))
    return size, square


def _shape(jpeg: bytes) -> Tuple[int, int]:
    # The header of a JPEG the engine itself encoded, not of a remote file.
    from PIL import Image

    with Image.open(io.BytesIO(jpeg)) as image:
        return image.size


def _load(cache, digest: str, url: str, size: int, square: bool, deadline: float, fresh: float):
    """The master, its shape, and the asked size when it was drawn along with it."""
    from shared.media.artwork_worker import ImageRejected, draw

    drawn = []

    def master() -> bytes:
        kept = cache.read(_name(digest, MASTER, False), newer_than=fresh)
        if kept:
            return kept
        with _FETCHES.turn(deadline, key=_host(url)):
            raw = _fetch(url, deadline)
            try:
                jpeg, wanted = draw(raw, [(MASTER, False), (size, square)], deadline=deadline)
            except ImageRejected as exc:
                # Bytes it cannot decode, or an image past its pixel limit: the
                # publisher's file, not the engine.
                raise Unavailable(f"Undecodable artwork: {exc}") from exc
        cache.retain(_name(digest, MASTER, False), jpeg, newer_than=fresh)
        drawn.append(wanted)
        return jpeg

    jpeg = _masters.run((str(cache.root), digest), master, deadline)
    shape = _shape(jpeg)
    _remember(_shapes, digest, shape, _MAX_SHAPES)
    return jpeg, shape, drawn[0] if drawn else None


def _open(cache, digest: str, url: str, size: int, square: bool, deadline: float):
    from shared.media.artwork_worker import draw

    fresh = time.time() - FRESH_SEC
    shape = _shapes.get(digest)
    asked = _worth(shape, size, square) if shape else (size, square)
    kept = cache.find(_name(digest, *asked), newer_than=fresh)
    if kept:
        return kept
    master, shape, drawn = _load(cache, digest, url, size, square, deadline, fresh)
    wanted = _worth(shape, size, square)

    def write(output) -> None:
        if wanted == (MASTER, False):
            output.write(master)
        else:
            output.write(drawn or draw(master, [wanted], deadline=deadline)[0])

    return cache.open(_name(digest, *wanted), write, deadline=deadline, newer_than=fresh)


def _remember(memory: dict, key, value, limit: int) -> None:
    memory.pop(key, None)
    memory[key] = value
    while len(memory) > limit:
        memory.pop(next(iter(memory)))


def open_artwork(url: str, size: int = DEFAULT_SIZE, square: bool = False):
    """The artwork at `url`, at most `size` pixels on a side, as a cache
    `Variant` whose open file the caller closes.

    Raises `Unavailable` when the publisher has no usable image there, and
    `OSError` (`Paused` among them) when it could not be drawn right now."""
    if size not in SIZES:
        raise ValueError("Invalid artwork size")
    expires = _failures.get(url)
    if expires is not None:
        if expires > time.monotonic():
            raise Unavailable("Artwork failed recently")
        _failures.pop(url, None)
    digest = hashlib.sha256(f"podcast-artwork\n{url}".encode()).hexdigest()
    try:
        return _open(_cache(), digest, url, size, square, time.monotonic() + _DEADLINE_SEC)
    except Unavailable as exc:
        log.info("Podcast artwork unavailable (%s): %s", exc, url)
        _remember(_failures, url, time.monotonic() + FAILURE_SEC, _MAX_FAILURES)
        raise
