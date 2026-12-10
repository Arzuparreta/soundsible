"""Where the base engine hands work to whichever products are installed.

The base never imports a product. A product registers its handlers here when
its component registers (``shared/main/__init__.py``); with none registered the
base does the neutral thing: no extra request context, nothing to do when a
preview file lands, recommendation rows in the order they came.
"""

from __future__ import annotations

import logging
from contextlib import AbstractContextManager, ExitStack
from pathlib import Path
from typing import Any, Callable, Iterable, Optional

logger = logging.getLogger(__name__)

RequestContext = Callable[[], AbstractContextManager[Any]]
PreviewReady = Callable[[str, Path], None]
Ranker = Callable[..., list[dict[str, Any]]]

_request_contexts: list[RequestContext] = []
_preview_ready: list[PreviewReady] = []
_ranker: Optional[Ranker] = None


def register_request_context(factory: RequestContext) -> None:
    """Enter ``factory()`` around every request that runs inside a work scope."""
    if factory not in _request_contexts:
        _request_contexts.append(factory)


def enter_request_contexts(stack: ExitStack) -> None:
    for factory in _request_contexts:
        stack.enter_context(factory())


def register_preview_ready(handler: PreviewReady) -> None:
    """Call ``handler(video_id, path)`` whenever a complete preview file is committed."""
    if handler not in _preview_ready:
        _preview_ready.append(handler)


def preview_ready(video_id: str, path: Path) -> None:
    for handler in _preview_ready:
        try:
            handler(video_id, path)
        except Exception:
            logger.debug("Preview-ready handler failed for %s", video_id, exc_info=True)


def register_recommendation_ranker(ranker: Ranker) -> None:
    """Order recommendation rows (``ranker(rows, source=...)``) before the base returns them."""
    global _ranker
    _ranker = ranker


def rank_recommendations(rows: Iterable[dict[str, Any]], *, source: str) -> list[dict[str, Any]]:
    return _ranker(rows, source=source) if _ranker is not None else list(rows)


# The media channel (`/api/v1/media/…`) answers a Ref by its kind. The base
# resolves the kinds it owns; a product registers the ones it adds. A resolver
# takes the Ref's id and returns the response, inside the request it answers.
MediaResolver = Callable[[str], Any]
_media_audio: dict[str, MediaResolver] = {}
_media_artwork: dict[str, MediaResolver] = {}
_media_image: Optional[Callable[[str], Any]] = None


def register_media(kind: str, *, audio: Optional[MediaResolver] = None,
                   artwork: Optional[MediaResolver] = None) -> None:
    """Answer ``/api/v1/media/<kind>:<id>`` with ``audio`` and ``…/artwork`` with ``artwork``."""
    if audio is not None:
        _media_audio[kind] = audio
    if artwork is not None:
        _media_artwork[kind] = artwork


def media_audio(kind: str) -> Optional[MediaResolver]:
    return _media_audio.get(kind)


def media_artwork(kind: str) -> Optional[MediaResolver]:
    return _media_artwork.get(kind)


def register_media_image(handler: Callable[[str], Any]) -> None:
    """Draw a remote picture the engine signed (``/api/v1/media/image/…``): ``handler(url)``."""
    global _media_image
    _media_image = handler


def media_image() -> Optional[Callable[[str], Any]]:
    return _media_image


# The sync channel (`/api/v1/sync`) answers the account's collection in one
# document. The product that owns the collection registers how it is named
# (``cursor()``) and built (``document(cursor)``); without one there is no
# document to send. ``cursor()`` only reads: the events that announce a change
# to the collection carry it (`shared/presence/realtime.py`).
SyncCursor = Callable[[], str]
SyncDocument = Callable[[str], dict[str, Any]]
_sync: Optional[tuple[SyncCursor, SyncDocument]] = None


def register_sync(*, cursor: SyncCursor, document: SyncDocument) -> None:
    global _sync
    _sync = (cursor, document)


def sync_source() -> Optional[tuple[SyncCursor, SyncDocument]]:
    return _sync
