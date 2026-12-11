"""The catalog artist and album Pages, from the catalog profile service (`catalog_profiles`).

A `catalog_artist` or `catalog_album` Ref carries what the profile service is
asked with: the name, and the provider id when the card that minted it knew
one (`shared/main/refs.py`). What the service could not reach makes the page
`partial`; an artist or album the catalog cannot place at all is still a page,
headed by the name it was opened with.
"""

from __future__ import annotations

from shared import pages
from shared.main.catalog import profiles as catalog_profiles, search as catalog_search
from shared.main.collection.saved_entities import catalog_bookmark
from shared.main.pages import cards
from shared.main.refs import catalog_album, catalog_album_ref, catalog_artist, catalog_artist_ref
from shared.refs import Ref

def named_artist(params: pages.Params) -> dict:
    name = catalog_search.clean(params.get("name", ""), 200)
    if not name:
        raise pages.PageUnavailable("name is required", 400)
    provider_id = catalog_search.clean(params.get("provider_id", ""), 32)
    try:
        ref = catalog_artist_ref(name, provider_id or None)
    except ValueError:
        raise pages.PageUnavailable("The artist reference exceeds the path limit", 400) from None
    return artist_page(ref, params)


def named_album(params: pages.Params) -> dict:
    name = catalog_search.clean(params.get("name", ""), 200)
    if not name:
        raise pages.PageUnavailable("name is required", 400)
    artist = catalog_search.clean(params.get("artist", ""), 200)
    provider_id = catalog_search.clean(params.get("provider_id", ""), 32)
    try:
        ref = catalog_album_ref(name, artist, provider_id or None)
    except ValueError:
        raise pages.PageUnavailable("The album reference exceeds the path limit", 400) from None
    return album_page(ref, params)


def _profile_facts(profile: dict, cached: bool) -> dict:
    facts = {"resolved": bool(profile.get("resolved")), "in_library": bool(profile.get("in_library")), "cached": cached}
    for key, stored in (("provider_id", "deezer_id"), ("artist_provider_id", "artist_deezer_id"),
                        ("record_type", "record_type"), ("genre", "genre")):
        if value := profile.get(stored):
            facts[key] = str(value)
    if isinstance(profile.get("duration"), (int, float)):
        facts["duration"] = profile["duration"]
    if isinstance(profile.get("artists"), list):
        facts["artists"] = [artist for artist in profile["artists"] if isinstance(artist, str)]
    if profile.get("reconciliation_needed"):
        facts["reconciliation_needed"] = True
    return facts


def artist_page(ref: Ref, params: pages.Params) -> dict:
    named = catalog_artist(ref.id)
    if named is None:
        raise pages.PageUnavailable("Unknown artist")
    profile, cached = catalog_profiles.artist_profile(named["name"], named["provider_id"])
    profile = cards.with_account(profile)
    name = (profile.get("metadata") or {}).get("name") or named["name"]
    artist_id = profile.get("deezer_id") or named["provider_id"]
    top = [cards.song(row, index=n) for n, row in enumerate(profile.get("top_tracks") or [], 1)]
    top = [card for card in top if card]

    def releases(key: str) -> list[dict]:
        found = [cards.release(entry, name, artist_id) for entry in profile.get(key) or []]
        return [card for card in found if card]

    def artists(key: str) -> list[dict]:
        found = [cards.artist(row.get("name") or "", provider_id=row.get("deezer_id"), picture=row.get("picture"), facts=row)
                 for row in profile.get(key) or []]
        return [card for card in found if card]
    latest = profile.get("latest_release")
    sections = [
        pages.section("latest", "hero", [card for card in [cards.release(latest, name, artist_id)] if card]
                      if latest else [], title=pages.message("main", "artist.latestRelease")),
        pages.section("top_tracks", "rows", top, title=pages.message("main", "artist.topTracks")),
        pages.section("albums", "grid", releases("albums"), title=pages.message("main", "artist.albums")),
        pages.section("singles_eps", "grid", releases("singles_eps"),
                      title=pages.message("main", "artist.singlesEps")),
        pages.section("related", "grid_round", artists("related_artists"),
                      title=pages.message("main", "artist.related")),
    ]
    head = pages.header(name, artwork=cards.remote_artwork((profile.get("metadata") or {}).get("picture")),
                        actions=cards.ARTIST[1:], collection_keys=catalog_bookmark(ref)["keys"])
    return {**pages.page("catalog_artist", name, sections, ref=ref, header=head,
                         partial=bool(profile.get("partial_failures"))),
            "catalog": {**_profile_facts(profile, cached), "candidates": artists("candidates")}}


def album_page(ref: Ref, params: pages.Params) -> dict:
    from shared.database import instance_db
    from shared.main.catalog.reconciliation import annotate_owned_recordings

    named = catalog_album(ref.id)
    if named is None:
        raise pages.PageUnavailable("Unknown album")
    profile, cached = catalog_profiles.album_profile(named["title"], named["artist"], named["provider_id"],
                                                named["artist_provider_id"])
    profile = cards.with_account(
        annotate_owned_recordings(profile, catalog_search.library_tracks(), instance_db()))
    artist_name = profile.get("artist") or named["artist"] or ""
    artist_id = profile.get("artist_deezer_id") or named["artist_provider_id"] or None
    tracks = []
    for row in profile.get("tracklist") or []:
        position = (row.get("raw") or {}).get("track_number")
        tracks.append(cards.song(row, index=position if isinstance(position, int) else None))
    more = [cards.release(entry, artist_name, artist_id) for entry in profile.get("more_by_artist") or []]
    sections = [
        pages.section("tracks", "rows", [card for card in tracks if card]),
        pages.section("more_by_artist", "rail", [card for card in more if card],
                      title=pages.message("main", "album.moreBy", artist=artist_name)),
    ]
    title = profile.get("title") or named["title"]
    head = pages.header(title, subtitle=artist_name or None, description=profile.get("label") or None,
                        artwork=cards.remote_artwork(profile.get("cover")),
                        date=profile.get("release_date") or profile.get("year"), actions=cards.ALBUM[1:],
                        collection_keys=catalog_bookmark(ref)["keys"])
    return {**pages.page("catalog_album", title, sections, ref=ref, header=head,
                         partial=bool(profile.get("partial_failures"))),
            "catalog": _profile_facts(profile, cached)}
