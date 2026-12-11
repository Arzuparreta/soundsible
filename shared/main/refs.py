"""The Refs Soundsible mints: catalog artists and albums, podcast shows and episodes.

Ids are opaque (`shared.refs.opaque`) and start with a layout version. A
catalog entity is named by what the catalog adapter needs to find it again:
its provider id when there is one, and its name. A show or an episode names a
feed or an enclosure the engine will fetch, so its id is signed
(`shared.media.media_paths.signed_id`).
"""

from __future__ import annotations

from typing import Optional

from shared.media.media_paths import signed_id, signed_value
from shared.refs import Ref, opaque, unpack

_LAYOUT = 1


def _parts(ident: str, count: int) -> Optional[list]:
    try:
        parts = unpack(ident)
    except ValueError:
        return None
    if len(parts) != count + 1 or parts[0] != _LAYOUT or not all(isinstance(p, str) for p in parts[1:]):
        return None
    return parts[1:]


def catalog_artist_ref(name: str, provider_id: Optional[str] = None) -> Ref:
    return Ref("catalog_artist", opaque(_LAYOUT, provider_id or "", name))


def catalog_artist(ident: str) -> Optional[dict]:
    """``{"name", "provider_id"}`` of a catalog_artist id, or None."""
    parts = _parts(ident, 2)
    if not parts or not parts[1].strip():
        return None
    return {"provider_id": parts[0] or None, "name": parts[1]}


def catalog_album_ref(title: str, artist: str = "", provider_id: Optional[str] = None,
                      artist_provider_id: Optional[str] = None) -> Ref:
    return Ref("catalog_album", opaque(_LAYOUT, provider_id or "", title, artist or "", artist_provider_id or ""))


def catalog_album(ident: str) -> Optional[dict]:
    """``{"title", "artist", "provider_id", "artist_provider_id"}`` of a catalog_album id, or None."""
    parts = _parts(ident, 4)
    if not parts or not parts[1].strip():
        return None
    return {"provider_id": parts[0] or None, "title": parts[1], "artist": parts[2] or None,
            "artist_provider_id": parts[3]}


def show_ref(rss_url: str) -> Ref:
    return Ref("show", signed_id("show", rss_url))


def show_feed(ident: str) -> Optional[str]:
    """The feed a show id names, when the engine minted it."""
    return signed_value("show", ident)


def episode_ref(enclosure_url: str, rss_url: Optional[str] = None) -> Ref:
    """An episode: its enclosure, and the feed that lists it when known (what a download describes it from)."""
    return Ref("episode", signed_id("episode", f"{enclosure_url}\n{rss_url or ''}"))


def episode_source(ident: str) -> Optional[tuple[str, Optional[str]]]:
    """``(enclosure_url, rss_url or None)`` of an episode id the engine minted, or None."""
    value = signed_value("episode", ident)
    if value is None or value.count("\n") != 1:
        return None
    enclosure, feed = value.split("\n")
    return (enclosure, feed or None) if enclosure else None


def episode_enclosure(ident: str) -> Optional[str]:
    source = episode_source(ident)
    return source[0] if source else None


def podcast_chart_episode_ref(country: str, show_id: str, episode_id: str) -> Ref:
    kind = "podcast_chart_episode"
    return Ref(kind, signed_id(kind, f"{country}:{show_id}:{episode_id}"))


def podcast_chart_episode(ident: str) -> tuple[str, str, str] | None:
    value = signed_value("podcast_chart_episode", ident)
    if value is None or value.count(":") != 2:
        return None
    country, show_id, episode_id = value.split(":")
    return country, show_id, episode_id
