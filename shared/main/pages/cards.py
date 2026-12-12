"""Cards for what Soundsible's pages list: songs, artists, albums, playlists, shows, episodes.

One function per thing a card can show, each taking the record a service
already returns (a catalog search row, a release, a collection item, a feed
episode) and returning a `pages.Card`. Which Ref a card carries is decided
here, once:

- a song the account holds is its collection item (`item:<item_id>`), played
  from the media channel like anything else in the collection;
- a song the catalog lists is a `catalog_track`: a preview by its video id
  when the row has one, otherwise the recording's description, matched to
  audio when the media path is opened (`media_paths.catalog_recording_ref`);
- artists and albums are `catalog_artist` and `catalog_album`
  (`shared/main/refs.py`), whose pages are built in `catalog.py` here.

Actions are the verbs each card offers; the client owns label, icon and gesture.
"""

from __future__ import annotations

import copy
from hashlib import sha256
from typing import Any, Mapping, Optional
from urllib.parse import unquote

from shared import pages
from shared.collection.items import recording_collection_keys
from shared.collection.refs import file_ref, item_ref
from shared.media.media_paths import artwork_path, catalog_recording_ref, catalog_track_ref, image_path
from shared.main.collection.saved_entities import catalog_bookmark
from shared.main.refs import catalog_album_ref, catalog_artist_ref, episode_ref, show_ref
from shared.refs import Ref
from shared.url_utils import validate_youtube_video_id

SONG_PLAYBACK = ("play", "play_next", "add_to_queue", "start_radio", "share")
SONG_COLLECTION = ("save", "favourite", "add_to_playlist")
OWNED_SONG = SONG_PLAYBACK + SONG_COLLECTION
CATALOG_SONG = SONG_PLAYBACK + ("download",) + SONG_COLLECTION
ARTIST = ("open", "save")
ALBUM = ("open", "save", "download")
PLAYLIST = ("open", "play")
EPISODE = ("play", "play_next", "add_to_queue", "download")


def remote_artwork(url: object) -> Optional[str]:
    """A remote picture through the engine, or None for anything that is not an http(s) URL."""
    if isinstance(url, str) and url.startswith(("https://", "http://")):
        try:
            return image_path(url)
        except ValueError:
            return None
    return None


def _catalog_artwork(url: object) -> Optional[str]:
    if isinstance(url, str) and url.startswith("/api/static/cover/"):
        suffix = url.removeprefix("/api/static/cover/")
        ref = file_ref(unquote(suffix)) if "/" not in suffix and "?" not in suffix and "#" not in suffix else None
        return artwork_path(ref) if ref else None
    return remote_artwork(url)


def _evidence(row: Mapping[str, Any]) -> dict[str, str]:
    external = row.get("external_ids") or {}
    return {field: str(external[field]) for field in ("deezer_id", "isrc", "musicbrainz_id")
            if isinstance(external.get(field), str) and external[field]}


def _owned_item(row: Mapping[str, Any]) -> Optional[str]:
    # A file the library holds answers to its track id too; `with_account`
    # replaces that with the collection item whenever there is an account.
    item_id = row.get("item_id") or row.get("track_id")
    return str(item_id) if item_id else None


def _catalog(card: dict, row: Mapping[str, Any], **facts: object) -> dict:
    details = {}
    for key in ("id", "source", "artist", "album", "track_id", "item_id", "attribution_url"):
        if value := row.get(key):
            details[key] = str(value)
    if row.get("type") in {"track", "library_track", "album", "artist"}:
        details["kind"] = row["type"]
    if isinstance(row.get("popularity"), (int, float)):
        details["popularity"] = row["popularity"]
    if row.get("recording_ambiguous"):
        details["recording_ambiguous"] = True
    for key, wire in (("external_ids", "external_ids"), ("raw", "recording")):
        if isinstance(row.get(key), dict):
            details[wire] = row[key]
    details.update({key: value for key, value in facts.items() if value is not None})
    return {**card, "catalog": details}


def with_account(body: dict) -> dict:
    """The account's collection items over a copy of a catalog body, shared by every account."""
    from shared.collection.items import Collection
    from shared.identity.user_context import current_user_id

    if not current_user_id():
        return body
    return Collection().annotate_catalog(copy.deepcopy(body))


def song(row: Mapping[str, Any], *, index: Optional[int] = None) -> Optional[dict]:
    """A song from catalog search, a top-tracks list or a tracklist."""
    title = str(row.get("title") or "").strip()
    if not title:
        return None
    duration = row.get("duration") if isinstance(row.get("duration"), (int, float)) else None
    owned = _owned_item(row)
    badges = ["in_library"] if (row.get("action_state") or {}).get("in_library") or owned else []
    if owned:
        ref = item_ref(owned)
        if ref is None:
            return None
        return _catalog(pages.card(ref, title, subtitle=row.get("artist") or row.get("subtitle"),
                                   artwork=artwork_path(ref), index=index, badges=badges,
                                   playable=pages.playable(ref, duration, item_id=owned), actions=OWNED_SONG), row)
    video = (row.get("external_ids") or {}).get("youtube_id")
    try:
        if row.get("source") == "youtube" and isinstance(video, str) and validate_youtube_video_id(video):
            source_kind = (row.get("raw") or {}).get("playback_source_kind")
            ref = catalog_track_ref(video, title, str(row.get("artist") or ""), duration,
                                    source_kind=source_kind if isinstance(source_kind, str) else None)
            keys = [f"yt:{video}"]
        else:
            artist = str(row.get("artist") or "").strip()
            if not artist:
                return None
            evidence = _evidence(row)
            ref = catalog_recording_ref(title, artist, duration, evidence,
                                        ambiguous=row.get("recording_ambiguous") is True)
            keys = recording_collection_keys({"external_ids": evidence})
    except ValueError:
        return None
    return _catalog(pages.card(ref, title, subtitle=row.get("artist") or row.get("subtitle"),
                               artwork=remote_artwork(row.get("cover")), index=index, badges=badges,
                               playable=pages.playable(ref, duration, collection_keys=keys),
                               actions=CATALOG_SONG if keys else SONG_PLAYBACK + ("download",)), row)


def artist(name: str, *, provider_id: Optional[str] = None, picture: object = None,
           in_library: bool = False, facts: Optional[Mapping[str, Any]] = None) -> Optional[dict]:
    name = (name or "").strip()
    if not name:
        return None
    try:
        ref = catalog_artist_ref(name, provider_id)
    except ValueError:
        return None
    card = pages.card(ref, name, artwork=_catalog_artwork(picture),
                      badges=["in_library"] if in_library else [], actions=ARTIST,
                      collection_keys=catalog_bookmark(ref)["keys"])
    facts = facts or {}
    return _catalog(card, facts, provider_id=str(provider_id) if provider_id else None,
                    fans=facts.get("nb_fans") if isinstance(facts.get("nb_fans"), (int, float)) else None)


def album(title: str, *, artist_name: str = "", provider_id: Optional[str] = None,
          artist_provider_id: Optional[str] = None, cover: object = None, date: object = None,
          in_library: bool = False, facts: Optional[Mapping[str, Any]] = None) -> Optional[dict]:
    title = (title or "").strip()
    if not title:
        return None
    try:
        ref = catalog_album_ref(title, artist_name, provider_id, artist_provider_id)
    except ValueError:
        return None
    card = pages.card(ref, title, subtitle=artist_name or None, artwork=_catalog_artwork(cover), date=date,
                      badges=["in_library"] if in_library else [], actions=ALBUM,
                      collection_keys=catalog_bookmark(ref)["keys"])
    facts = facts or {}
    return _catalog(card, facts, provider_id=str(provider_id) if provider_id else None,
                    record_type=str(facts["record_type"]) if facts.get("record_type") else None)


def search_row(row: Mapping[str, Any]) -> Optional[dict]:
    """Any catalog search row, by its type."""
    kind = row.get("type")
    external = row.get("external_ids") or {}
    raw = row.get("raw") or {}
    in_library = bool((row.get("action_state") or {}).get("in_library"))
    if kind in ("track", "library_track"):
        return song(row)
    if kind == "artist":
        return artist(str(row.get("title") or ""), provider_id=external.get("deezer_artist_id"),
                      picture=row.get("cover"), in_library=in_library, facts=row)
    if kind == "album":
        return album(str(row.get("title") or ""), artist_name=str(row.get("artist") or ""),
                     provider_id=external.get("deezer_album_id"),
                     artist_provider_id=raw.get("deezer_artist_id"), cover=row.get("cover"),
                     in_library=in_library, facts=row)
    return None


def release(entry: Mapping[str, Any], artist_name: str, artist_provider_id: Optional[str]) -> Optional[dict]:
    """One of an artist's releases, as the discography lists it."""
    return album(str(entry.get("title") or ""), artist_name=artist_name,
                 provider_id=str(entry.get("deezer_id") or "") or None, artist_provider_id=artist_provider_id,
                 cover=entry.get("cover"), date=entry.get("release_date") or entry.get("year"), facts=entry)


def collection_song(item: Mapping[str, Any]) -> Optional[dict]:
    """A song in the account's collection, from `Collection.snapshot()`."""
    item_id = item.get("item_id")
    title = str(item.get("title") or "").strip()
    if not item_id or not title:
        return None
    ref = item_ref(str(item_id))
    if ref is None:
        return None
    duration = item.get("duration") if isinstance(item.get("duration"), (int, float)) else None
    return pages.card(ref, title, subtitle=item.get("artist") or None, artwork=artwork_path(ref),
                      badges=["downloaded"] if item.get("source") != "preview" else [],
                      playable=None if item.get("unavailable") else pages.playable(ref, duration, item_id=str(item_id)),
                      actions=OWNED_SONG)


def playlist(playlist_id: str, name: str) -> dict:
    ref = Ref("playlist", playlist_id)
    return pages.card(ref, name, artwork=artwork_path(ref), actions=PLAYLIST)


def show(rss_url: str, title: str, *, author: str = "", image: object = None, subscribed: bool = False) -> Optional[dict]:
    try:
        ref = show_ref(rss_url)
    except ValueError:
        return None
    return pages.card(ref, title or rss_url, subtitle=author or None, artwork=remote_artwork(image),
                      actions=("open", "unsubscribe" if subscribed else "subscribe"))


def episode(row: Mapping[str, Any], rss_url: Optional[str] = None) -> Optional[dict]:
    """An episode from a parsed feed (`podcast_rss.parse_feed`) at ``rss_url``."""
    enclosure = row.get("enclosure_url")
    if not isinstance(enclosure, str) or not enclosure:
        return None
    duration = row.get("duration_sec") or None
    try:
        ref = episode_ref(enclosure, rss_url)
        playable = pages.playable(ref, duration)
    except ValueError:
        # A CDN URL may exceed the Ref path budget. Keep the row and its feed
        # metadata, while withholding Media and Commands for that enclosure.
        digest = sha256(f"{rss_url}\n{enclosure}".encode()).hexdigest()
        ref = Ref("episode", f"external-{digest}")
        playable = None
    card = pages.card(ref, str(row.get("title") or "").strip() or enclosure, artwork=remote_artwork(row.get("image")),
                      date=row.get("published"), playable=playable, actions=EPISODE if playable else ())
    card["episode"] = {"guid": str(row.get("guid") or ref), "enclosure": enclosure}
    if isinstance(row.get("published"), str):
        card["episode"]["published"] = row["published"]
    return card
