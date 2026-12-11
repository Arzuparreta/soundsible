"""Pages: the content screens the engine composes (`pages.Page`).

Home, Search, a catalog artist or album, a podcast show: each is one Page of
titled Sections of Cards, which every client draws with its own components
(docs/internal/platform/CONTRACT.md#pages). Collection screens are not Pages;
clients compute them from Sync. Section titles are Messages (`message`): the
client localises them, so a Page holds no display text of the engine's own.

This package is the page model and the registry. A product registers a
builder for each page it composes: by name for pages that are not about one
thing (`home`, `search`), by Ref kind for pages that are. Builders call
services and return plain dicts; they import neither Flask nor routes.
"""

from __future__ import annotations

import re
import time
from typing import Callable, Iterable, Mapping, Optional

from shared.media.media_paths import audio_path
from shared.refs import Ref

Params = Mapping[str, str]
NamedBuilder = Callable[[Params], dict]
RefBuilder = Callable[[Ref, Params], dict]

_named: dict[str, NamedBuilder] = {}
_by_kind: dict[str, RefBuilder] = {}


class PageUnavailable(Exception):
    """The page cannot be composed: the thing it is about does not exist, or the request is unusable."""

    def __init__(self, message: str, status: int = 404):
        super().__init__(message)
        self.status = status


def register_named(name: str, builder: NamedBuilder) -> None:
    _named[name] = builder


def register_kind(kind: str, builder: RefBuilder) -> None:
    _by_kind[kind] = builder


def build_named(name: str, params: Params) -> dict:
    builder = _named.get(name)
    if builder is None:
        raise PageUnavailable(f"No page named {name}")
    return builder(params)


def build(ref: Ref, params: Params) -> dict:
    builder = _by_kind.get(ref.kind)
    if builder is None:
        raise PageUnavailable(f"No page for {ref.kind}")
    return builder(ref, params)


# --- The model -------------------------------------------------------------


def playable(ref: Ref | str, duration: Optional[float] = None, *, item_id: Optional[str] = None,
             collection_keys: Optional[list[str]] = None) -> dict:
    value = {"ref": str(ref), "media": audio_path(ref), "duration": duration}
    if item_id is not None:
        value["item_id"] = item_id
    if collection_keys:
        value["collection_keys"] = collection_keys
    return value


def card(ref: Ref | str, title: str, *, subtitle: Optional[str] = None, artwork: Optional[str] = None,
         date: Optional[str] = None, index: Optional[int] = None, badges: Iterable[str] = (), playable: Optional[dict] = None,
         actions: Iterable[str] = (), collection_keys: Optional[list[str]] = None) -> dict:
    value = {
        "ref": str(ref),
        "title": title,
        "subtitle": subtitle or None,
        "artwork": artwork or None,
        "date": calendar_date(date),
        "index": index,
        "badges": list(badges),
        "playable": playable,
        "actions": list(actions),
    }
    if collection_keys:
        value["collection_keys"] = collection_keys
    return value


_DATE = re.compile(r"[0-9]{4}(-[0-9]{2}(-[0-9]{2})?)?")


def calendar_date(value: object) -> Optional[str]:
    """The calendar part of an ISO 8601 date or timestamp, or a bare year; None otherwise."""
    if isinstance(value, int) and 1000 <= value <= 9999:
        return str(value)
    if not isinstance(value, str):
        return None
    head = value.strip()[:10]
    match = _DATE.match(head)
    return match.group(0) if match and match.group(0) != "0000" else None


def message(catalogue: str, key: str, **params: str) -> dict:
    """A string the client localises: ``key`` in its ``catalogue`` dictionary, with ``{name}`` params."""
    return {"catalogue": catalogue, "key": key, "params": {name: str(value) for name, value in params.items()}}


def section(section_id: str, layout: str, cards: list[dict], *, title: Optional[dict] = None,
            note: Optional[dict] = None, total: Optional[int] = None) -> Optional[dict]:
    """A section, or None when it has no cards (an empty section is never sent)."""
    if not cards:
        return None
    return {"id": section_id, "title": title, "layout": layout, "note": note,
            "total": total if total is not None and total > len(cards) else None, "cards": cards}


def header(title: str, *, subtitle: Optional[str] = None, description: Optional[str] = None,
           artwork: Optional[str] = None, date: object = None, actions: Iterable[str] = (),
           collection_keys: Optional[list[str]] = None) -> dict:
    value = {"title": title, "subtitle": subtitle or None, "description": description or None,
             "artwork": artwork or None, "date": calendar_date(date), "actions": list(actions)}
    if collection_keys:
        value["collection_keys"] = collection_keys
    return value


def page(kind: str, title: Optional[str], sections: Iterable[Optional[dict]], *, ref: Ref | str | None = None,
         header: Optional[dict] = None, cursor: Optional[str] = None, partial: bool = False) -> dict:
    return {
        "kind": kind,
        "ref": str(ref) if ref is not None else None,
        "title": title,
        "header": header,
        "sections": [value for value in sections if value is not None],
        "cursor": cursor,
        "partial": bool(partial),
        "generated_at": int(time.time()),
    }
