"""Catalog artist and album profiles: what the catalog knows about one artist or one album.

The service behind `/api/catalog/artist`, `/api/catalog/album`, the artist
discography and album downloads, and the catalog Pages (`shared/main/pages/`).
Flask-free: the routes and the page builders both call it. Results are
memoized (`catalog_search.artist_memo`, `album_memo`, `_discography_memo`).
"""

from __future__ import annotations

import logging
import re
import time
from concurrent.futures import ThreadPoolExecutor
from datetime import date
from typing import Any

from shared.identification import Agreement, Comparison, Scale, decide, level

try:
    import gevent  # noqa: F401  # imported to probe availability
    from gevent import spawn, joinall
    _HAS_GEVENT = True
except ImportError:  # pragma: no cover
    _HAS_GEVENT = False

from shared.artist_aliases import primary_deezer_artist
from shared import deezer_catalog
from shared.deezer_catalog import (
    annotate_recording_variants,
    duration_seconds,
    extract_year,
)
from shared.memo import Memo
from shared.main.listening.discovery_graph_store import load_artist_discography
from shared.providers import deezer
from shared.text_utils import (
    fold_text,
    sanitize_cli_message,
)
from shared.main.catalog import search as catalog_service

logger = logging.getLogger(__name__)


def artist_profile(name: str, deezer_id: str | None = None) -> tuple[dict[str, Any], bool]:
    """(profile, cached) of the artist named ``name``, resolved through ``deezer_id`` when known."""
    if deezer_id:
        deezer_id = primary_deezer_artist(deezer_id)
    cache_key = f"artist:{deezer_id or name.casefold()}"
    return catalog_service.memo_resolve(
        catalog_service.artist_memo, cache_key, lambda: _artist_profile_uncached(name, deezer_id)
    )


def album_profile(name: str, artist: str | None = None, deezer_id: str | None = None,
                  artist_deezer_id: str = "") -> tuple[dict[str, Any], bool]:
    """(profile, cached) of an album, as of the library's current revision."""
    tracks = catalog_service.library_tracks()
    library_db = getattr(tracks, 'search_db', None)
    revision = library_db.get_library_revision() if library_db is not None else ''
    lookup = deezer_id or (name + "|" + (artist or "") + "|" + artist_deezer_id).casefold()
    return catalog_service.memo_resolve(
        catalog_service.album_memo, f"album:{lookup}|library:{revision}",
        lambda: _album_profile_uncached(name, artist, deezer_id, artist_deezer_id),
    )


def artist_discography(deezer_id: str) -> tuple[dict[str, Any], bool]:
    """(discography, cached): an artist's albums, singles and EPs as one list of songs."""
    return catalog_service.memo_resolve(
        _discography_memo, f"discography:{deezer_id}", lambda: _deezer_artist_discography(deezer_id)
    )


def album_record(deezer_id: str) -> dict[str, Any]:
    """The album as the catalog lists it, uncached: what reconciling and downloading trust."""
    return _deezer_album_profile(deezer_id)


def _deezer_artist_profile(artist_id: str) -> dict[str, Any]:
    data = deezer.artist(artist_id)
    return {
        "name": (data.get("name") or "").strip(),
        "picture": deezer.image(data, "picture"),
        "nb_fans": int(data.get("nb_fan") or 0),
    }






_ISO_DATE_RE = re.compile(r"^[1-9]\d{3}-\d{2}-\d{2}$")


def _iso_release_date(value: Any) -> str:
    raw = str(value or "").strip()
    if not _ISO_DATE_RE.match(raw):
        return ""
    try:
        date.fromisoformat(raw)
    except ValueError:
        return ""
    return raw


def _release_sort_key(entry: dict[str, Any]) -> str:
    release_date = str(entry.get("release_date") or "").strip()
    if release_date:
        return release_date
    year = entry.get("year")
    if isinstance(year, int) and year > 0:
        return f"{year:04d}-00-00"
    return ""


def _deezer_artist_releases(artist_id: str, limit: int = 100) -> dict[str, list[dict[str, Any]]]:
    """Fetch an artist's releases once and split them into albums vs singles/EPs.

    Deezer accepts a `type` argument on this endpoint but ignores it — every
    value returns the same mixed rows — so passing "album" and "single,ep"
    fetched the identical list twice and rendered both rails identically.
    `record_type` on each row is what actually distinguishes them.
    """
    rows = load_artist_discography(artist_id, timeout=8.0)[:min(limit, 100)]
    albums: list[dict[str, Any]] = []
    singles_eps: list[dict[str, Any]] = []
    for row in rows:
        if not isinstance(row, dict):
            continue
        album_id = str(row.get("id") or "")
        title = catalog_service.clean(row.get("title"))
        if not album_id or not title:
            continue
        record_type = catalog_service.norm(row.get("record_type"))
        release_date = _iso_release_date(row.get("release_date"))
        entry = {
            "deezer_id": album_id,
            "title": title,
            "cover": deezer.image(row, "cover"),
            "year": extract_year(row.get("release_date")),
            "release_date": release_date,
            "record_type": record_type or "album",
        }
        # Anything Deezer does not label as a single/EP is treated as an album so
        # an unfamiliar record_type stays visible rather than vanishing.
        if record_type in ("single", "ep"):
            singles_eps.append(entry)
        else:
            albums.append(entry)
    return {"albums": albums, "singles_eps": singles_eps}


def _gather(
    jobs: tuple[tuple[str, Any], ...],
    failures: list[dict[str, str]],
) -> dict[str, Any]:
    """Run independent fetchers concurrently under gevent, serially without it.

    A greenlet that raises stores the error on `.exception` and leaves `.value`
    as None instead of re-raising, and one that outruns `joinall`'s deadline
    leaves both unset — so failures have to be read from `.successful()` rather
    than caught around `.value`, which would silently yield None.
    """
    results: dict[str, Any] = {}
    if not _HAS_GEVENT:
        for label, fn in jobs:
            try:
                results[label] = fn()
            except Exception as exc:
                logger.info("Deezer %s fetch failed: %s", label, exc)
                failures.append({"source": "deezer", "error": sanitize_cli_message(str(exc))})
        return results

    spawned = [(label, spawn(fn)) for label, fn in jobs]
    joinall([job for _, job in spawned], timeout=catalog_service.DEEZER_FANOUT_TIMEOUT_SEC)
    for label, job in spawned:
        if job.successful():
            results[label] = job.value
            continue
        exc = job.exception
        reason = sanitize_cli_message(str(exc)) if exc else "timed out"
        job.kill(block=False)
        logger.info("Deezer %s fetch failed: %s", label, reason)
        failures.append({"source": "deezer", "error": reason})
    return results




_VARIOUS_ARTISTS_DEEZER_ID = "5080"


def _deezer_album_credits(data: dict[str, Any]) -> tuple[str, list[str], str | None]:
    """The album's credited artists, and the one artist whose other releases
    "More by" may list: only a single credited artist that is not Deezer's
    Various Artists bucket."""
    artist_row = data.get("artist") if isinstance(data.get("artist"), dict) else {}
    credits = deezer_catalog.main_contributors(data)
    if not credits:
        fallback_name = catalog_service.clean(artist_row.get("name"))
        if fallback_name:
            credits = [(str(artist_row.get("id") or "").strip(), fallback_name)]
    names = [name for _, name in credits]
    artist_deezer_id: str | None = None
    if len(credits) == 1:
        candidate_id = credits[0][0] or str(artist_row.get("id") or "").strip()
        if candidate_id and candidate_id != _VARIOUS_ARTISTS_DEEZER_ID:
            artist_deezer_id = primary_deezer_artist(candidate_id)
    return ", ".join(names), names, artist_deezer_id


def _deezer_album_profile(album_id: str) -> dict[str, Any]:
    data = deezer.album(album_id)
    artist_row = data.get("artist") if isinstance(data.get("artist"), dict) else {}
    title = catalog_service.clean(data.get("title"))
    artist, artists, artist_deezer_id = _deezer_album_credits(data)
    cover = deezer.image(data, "cover")
    release_date = _iso_release_date(data.get("release_date"))
    year = extract_year(data.get("release_date"))
    label = catalog_service.clean(data.get("label"), 200)
    record_type = catalog_service.norm(data.get("record_type")) or "album"
    genre_names: list[str] = []
    genres = data.get("genres") if isinstance(data.get("genres"), dict) else {}
    gen_data = genres.get("data") if isinstance(genres.get("data"), list) else []
    for g in gen_data:
        if isinstance(g, dict) and g.get("name"):
            genre_names.append(str(g["name"]).strip())

    track_rows = data.get("tracks") if isinstance(data.get("tracks"), dict) else {}
    embedded = track_rows.get("data") if isinstance(track_rows.get("data"), list) else []
    embedded = [row for row in embedded if isinstance(row, dict)]
    # The tracks endpoint names each song's own artist but not the record it is
    # on, which is this one.
    this_album = {
        "id": data.get("id") or album_id,
        "title": title,
        "cover_xl": data.get("cover_xl"),
        "cover_big": data.get("cover_big"),
        "cover_medium": data.get("cover_medium"),
        "release_date": data.get("release_date"),
        "artist": artist_row,
    }
    tracklist: list[dict[str, Any]] = []
    for row in _deezer_album_tracks(album_id, embedded):
        # A row's own album fields win; this record fills what it leaves out,
        # including the release date its listing never carries.
        own = row.get("album") if isinstance(row.get("album"), dict) else {}
        row = {**row, "album": {**this_album, **{k: v for k, v in own.items() if v not in (None, "")}}}
        item = deezer_catalog.track_to_catalog_item(row)
        if item:
            tracklist.append(item)
    annotate_recording_variants(tracklist)

    duration = duration_seconds(data.get("duration")) or 0
    if not duration:
        duration = sum(int(item.get("duration") or 0) for item in tracklist)

    return {
        "title": title,
        "artist": artist,
        "artists": artists,
        "artist_deezer_id": artist_deezer_id,
        "cover": cover,
        "year": year,
        "release_date": release_date,
        "label": label,
        "duration": duration,
        "record_type": record_type,
        "genre": ", ".join(genre_names) if genre_names else "",
        "tracklist": tracklist,
    }


# No release runs this long; it bounds a malformed `total`.
_ALBUM_TRACKS_MAX = 500


def _deezer_album_tracks(album_id: str, embedded: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Every song on the record, each with its disc and position.

    `album/{id}` embeds at most 25 tracks and says nothing about the rest, so a
    47-track reissue showed 25 on its page. `album/{id}/tracks` lists them all,
    with the disc and position a download needs. The embedded rows stay the
    answer when that listing fails before it has more to offer.
    """
    rows: list[dict[str, Any]] = []
    try:
        while len(rows) < _ALBUM_TRACKS_MAX:
            page = deezer.album_tracks(album_id, index=len(rows))
            listed = page.get("data") if isinstance(page.get("data"), list) else []
            listed = [row for row in listed if isinstance(row, dict)]
            rows.extend(listed)
            if not listed or len(rows) >= int(page.get("total") or 0):
                break
    except Exception as exc:
        logger.info("Album tracklist fetch failed for %s: %s", album_id, exc)
    return rows if len(rows) >= len(embedded) else embedded


#: What an artist released under their own name. A compilation is somebody
#: else's record that happens to include them.
_DISCOGRAPHY_RELEASE_TYPES = ("album", "single", "ep")
#: Listings fetched at once: well inside Deezer's quota with room for pages.
_DISCOGRAPHY_WORKERS = 3
#: No artist anyone means to keep whole runs past this; it bounds a runaway.
_DISCOGRAPHY_MAX_SONGS = 2000
_discography_memo = Memo(ttl_sec=600, maxsize=64)


def _discography_release_credit(artist_id: str, name: str, release_id: str, rows: list[dict]) -> str:
    performers = [row.get("artist") for row in rows if isinstance(row.get("artist"), dict)]
    if performers and all(
        primary_deezer_artist(str(row.get("id") or "")) == artist_id
        for row in performers
    ):
        return name
    # An artist's discography can list a jointly credited release. Check only
    # the records whose track performers do not substantiate the page artist.
    try:
        credit, _, _ = _deezer_album_credits(deezer.album(release_id))
        return credit
    except Exception as exc:
        logger.info("Discography release credit unavailable for %s: %s", release_id, exc)
        return ""


def _deezer_artist_discography(artist_id: str) -> dict[str, Any]:
    """Everything an artist released under their own name, each song once.

    Albums come first, then singles and EPs, so a recording that came out on a
    single and again on its album (one ISRC) is kept once, on the album. A
    release whose listing cannot be read is named in `partial_failures` rather
    than silently missing.
    """
    artist = deezer.artist(artist_id)
    name = catalog_service.clean(artist.get("name"))
    releases = _deezer_artist_releases(artist_id)
    ordered = [
        release
        for kind in _DISCOGRAPHY_RELEASE_TYPES
        for release in releases["albums"] + releases["singles_eps"]
        if release["record_type"] == kind
    ]
    with ThreadPoolExecutor(max_workers=_DISCOGRAPHY_WORKERS) as pool:
        listings = list(pool.map(lambda release: _deezer_album_tracks(release["deezer_id"], []), ordered))

    seen: set[str] = set()
    kept_releases: list[dict[str, Any]] = []
    tracklist: list[dict[str, Any]] = []
    failures: list[str] = []
    truncated = False
    for release, rows in zip(ordered, listings):
        if not rows:
            failures.append(release["title"])
            continue
        credit = _discography_release_credit(artist_id, name, release["deezer_id"], rows)
        this_release = {
            "id": release["deezer_id"],
            "title": release["title"],
            "cover_xl": release["cover"],
            "release_date": release.get("year"),
            "artist": {"name": credit},
        }
        songs: list[dict[str, Any]] = []
        for row in rows:
            item = deezer_catalog.track_to_catalog_item({**row, "album": this_release})
            if not item:
                continue
            isrc = item["external_ids"].get("isrc")
            identity = f"isrc:{isrc}" if isrc else item["id"]
            if identity in seen:
                continue
            if len(tracklist) + len(songs) >= _DISCOGRAPHY_MAX_SONGS:
                truncated = True
                break
            seen.add(identity)
            songs.append(item)
        if songs:
            kept_releases.append({
                "deezer_id": release["deezer_id"],
                "title": release["title"],
                "artist": credit,
                "record_type": release["record_type"],
                "year": release["year"],
                "track_ids": [song["id"] for song in songs],
            })
            tracklist.extend(songs)
        if truncated:
            break
    annotate_recording_variants(tracklist)
    return {
        "artist": name,
        "deezer_id": artist_id,
        "releases": kept_releases,
        "tracklist": tracklist,
        "partial_failures": failures,
        "truncated": truncated,
    }



_RELEASE_EDITION_SUFFIX = re.compile(
    r"\s*[\[(](?:remaster(?:ed)?(?: \d{4})?|\d{4} remaster(?:ed)?)[\])]$", re.IGNORECASE,
)


# A Deezer album is the release asked for when its credited artist and its
# title agree; an edition ("Deluxe", "Remastered") counts only when no row is
# the title exactly.
RELEASE = Scale(level("release", {"artist", "edition_title"}))


def _resolve_album_deezer_id(name: str, artist: str, artist_deezer_id: str = "") -> str | None:
    """Resolve a release only when its title and credited artist agree."""
    rows = deezer.search_albums(f"{name} {artist}".strip())
    wanted_title, wanted_artist = fold_text(name), fold_text(artist)

    def dimensions(row: dict[str, Any]) -> dict[str, Agreement]:
        credit = row.get("artist") if isinstance(row.get("artist"), dict) else {}
        if artist_deezer_id:
            same_artist = primary_deezer_artist(str(credit.get("id") or "")) == primary_deezer_artist(artist_deezer_id)
        else:
            same_artist = fold_text(credit.get("name")) == wanted_artist
        title = catalog_service.clean(row.get("title"))
        exact = fold_text(title) == wanted_title
        return {
            "artist": Agreement.AGREE if same_artist else Agreement.CONFLICT,
            # An exact title is also the title once editions are read away, so
            # its agreements contain an edition's and it wins over one.
            "title": Agreement.AGREE if exact else Agreement.UNKNOWN,
            "edition_title": (
                Agreement.AGREE if exact or fold_text(_RELEASE_EDITION_SUFFIX.sub("", title)) == wanted_title
                else Agreement.CONFLICT
            ),
        }

    albums = [row for row in rows if str(row.get("id") or "").isdigit()]
    verdict = decide(
        [Comparison(str(row["id"]), dimensions(row)) for row in albums], RELEASE,
        # Two rows of one release id are one release.
        same_entity=lambda a, b: a.candidate_id == b.candidate_id,
    )
    return verdict.entity_id if verdict.resolved else None




def _artist_profile_uncached(name: str, deezer_id: str | None) -> dict[str, Any]:
    now = time.time()
    library_keys = catalog_service.library_artist_keys(name)

    resolved_id: str | None = None
    candidates: list[dict[str, Any]] = []
    metadata: dict[str, Any] = {}
    top_tracks: list[dict[str, Any]] = []
    albums: list[dict[str, Any]] = []
    singles_eps: list[dict[str, Any]] = []
    related: list[dict[str, Any]] = []
    resolved = False
    failures: list[dict[str, str]] = []

    try:
        resolved_id, candidates = deezer_catalog.resolve_artist_id(name, deezer_id)
    except Exception as exc:
        logger.info("Artist resolve failed for %r: %s", name, exc)
        failures.append({"source": "deezer", "error": sanitize_cli_message(str(exc))})

    if resolved_id:
        resolved = True
        artist_id = resolved_id
        results = _gather(
            (
                ("profile", lambda: _deezer_artist_profile(artist_id)),
                ("top", lambda: deezer_catalog.artist_top_tracks(artist_id, 50, library_keys)),
                ("releases", lambda: _deezer_artist_releases(artist_id, 100)),
                ("related", lambda: deezer_catalog.related_artists(artist_id, 20)),
            ),
            failures,
        )
        metadata = results.get("profile") or {}
        top_tracks = results.get("top") or []
        releases = results.get("releases") or {}
        albums = releases.get("albums") or []
        singles_eps = releases.get("singles_eps") or []
        related = results.get("related") or []

    dated_releases = [entry for entry in (*albums, *singles_eps) if _release_sort_key(entry)]
    latest_release = max(dated_releases, key=_release_sort_key) if dated_releases else None

    return {
        "name": name,
        "resolved": resolved,
        "deezer_id": resolved_id,
        "metadata": metadata,
        "candidates": candidates,
        "top_tracks": top_tracks,
        "albums": albums,
        "singles_eps": singles_eps,
        "latest_release": latest_release,
        "related_artists": related,
        "in_library": bool(library_keys),
        "partial_failures": failures,
        "cached": False,
        "generated_at": int(now),
    }




def _album_profile_uncached(
    name: str, artist: str | None, deezer_id: str | None, expected_artist_id: str = "",
) -> dict[str, Any]:
    now = time.time()
    library_keys = catalog_service.library_album_keys(name, artist or "")

    title = name
    album_artist = artist or ""
    album_artists: list[str] = [album_artist] if album_artist else []
    artist_deezer_id: str | None = None
    cover = ""
    year: int | None = None
    release_date = ""
    label = ""
    duration = 0
    record_type = ""
    genre = ""
    tracklist: list[dict[str, Any]] = []
    more_by_artist: list[dict[str, Any]] = []
    resolved = False
    failures: list[dict[str, str]] = []

    if not deezer_id and (artist or expected_artist_id):
        try:
            deezer_id = _resolve_album_deezer_id(name, artist or "", expected_artist_id)
        except Exception as exc:
            logger.info("Album resolve failed for %r: %s", name, exc)
            failures.append({"source": "deezer", "error": sanitize_cli_message(str(exc))})

    if deezer_id:
        try:
            profile = _deezer_album_profile(deezer_id)
            title = profile["title"] or title
            album_artist = profile["artist"] or album_artist
            raw_artists = profile.get("artists")
            if isinstance(raw_artists, list) and raw_artists:
                album_artists = [str(a).strip() for a in raw_artists if str(a).strip()]
            else:
                album_artists = [album_artist] if album_artist else []
            artist_deezer_id = profile.get("artist_deezer_id") or None
            cover = profile["cover"]
            year = profile["year"]
            release_date = profile.get("release_date") or ""
            label = profile.get("label") or ""
            duration = int(profile.get("duration") or 0)
            record_type = profile.get("record_type") or ""
            genre = profile["genre"]
            tracklist = profile["tracklist"]
            resolved = True
        except Exception as exc:
            logger.info("Album profile fetch failed for %s: %s", deezer_id, exc)
            failures.append({"source": "deezer", "error": sanitize_cli_message(str(exc))})

    if resolved and artist_deezer_id:
        results = _gather(
            (("more_by_artist", lambda: _deezer_artist_releases(artist_deezer_id, 100)),),
            failures,
        )
        releases = results.get("more_by_artist") or {}
        seen_ids: set[str] = {str(deezer_id)}
        candidates: list[dict[str, Any]] = []
        for entry in (*(releases.get("albums") or []), *(releases.get("singles_eps") or [])):
            entry_id = str(entry.get("deezer_id") or "")
            if not entry_id or entry_id in seen_ids:
                continue
            seen_ids.add(entry_id)
            candidates.append(entry)
        candidates.sort(key=_release_sort_key, reverse=True)
        more_by_artist = candidates[:12]

    return {
        "title": title,
        "artist": album_artist,
        "artists": album_artists,
        "artist_deezer_id": artist_deezer_id,
        "cover": cover,
        "year": year,
        "release_date": release_date,
        "label": label,
        "duration": duration,
        "record_type": record_type,
        "genre": genre,
        "tracklist": tracklist,
        "more_by_artist": more_by_artist,
        # The record the page settled on, when the link only named it: what a
        # download of the whole album asks for.
        "deezer_id": deezer_id if resolved else None,
        "in_library": bool(library_keys),
        "resolved": resolved,
        "partial_failures": failures,
        "cached": False,
        "generated_at": int(now),
    }
