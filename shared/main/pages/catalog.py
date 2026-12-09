"""The catalog artist and album Pages, from the catalog profile service (`catalog_profiles`).

A `catalog_artist` or `catalog_album` Ref carries what the profile service is
asked with: the name, and the provider id when the card that minted it knew
one (`shared/main/refs.py`). What the service could not reach makes the page
`partial`; an artist or album the catalog cannot place at all is still a page,
headed by the name it was opened with.
"""

from __future__ import annotations

from shared import pages
from shared.main import catalog_profiles, catalog_search
from shared.main.pages import cards
from shared.main.refs import catalog_album, catalog_artist
from shared.refs import Ref

_TOP_TRACKS = 10


def artist_page(ref: Ref, params: pages.Params) -> dict:
    named = catalog_artist(ref.id)
    if named is None:
        raise pages.PageUnavailable("Unknown artist")
    profile, _ = catalog_profiles.artist_profile(named["name"], named["provider_id"])
    profile = cards.with_account(profile)
    name = (profile.get("metadata") or {}).get("name") or named["name"]
    artist_id = profile.get("deezer_id") or named["provider_id"]
    top = [cards.song(row, index=n) for n, row in enumerate(profile.get("top_tracks") or [], 1)]
    top = [card for card in top if card]

    def releases(key: str) -> list[dict]:
        found = [cards.release(entry, name, artist_id) for entry in profile.get(key) or []]
        return [card for card in found if card]

    related = [cards.artist(row.get("name") or "", provider_id=row.get("deezer_id"), picture=row.get("picture"))
               for row in profile.get("related_artists") or []]
    latest = profile.get("latest_release")
    sections = [
        pages.section("latest", "hero", [card for card in [cards.release(latest, name, artist_id)] if card]
                      if latest else [], title=pages.message("main", "artist.latestRelease")),
        pages.section("top_tracks", "rows", top[:_TOP_TRACKS], title=pages.message("main", "artist.topTracks"),
                      total=len(top)),
        pages.section("albums", "grid", releases("albums"), title=pages.message("main", "artist.albums")),
        pages.section("singles_eps", "grid", releases("singles_eps"),
                      title=pages.message("main", "artist.singlesEps")),
        pages.section("related", "grid_round", [card for card in related if card],
                      title=pages.message("main", "artist.related")),
    ]
    head = pages.header(name, artwork=cards.remote_artwork((profile.get("metadata") or {}).get("picture")),
                        actions=cards.ARTIST[1:])
    return pages.page("catalog_artist", name, sections, ref=ref, header=head,
                      partial=bool(profile.get("partial_failures")))


def album_page(ref: Ref, params: pages.Params) -> dict:
    from shared.database import instance_db
    from shared.main.catalog_reconciliation import annotate_owned_recordings

    named = catalog_album(ref.id)
    if named is None:
        raise pages.PageUnavailable("Unknown album")
    profile, _ = catalog_profiles.album_profile(named["title"], named["artist"], named["provider_id"],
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
                        date=profile.get("release_date") or profile.get("year"), actions=cards.ALBUM[1:])
    return pages.page("catalog_album", title, sections, ref=ref, header=head,
                      partial=bool(profile.get("partial_failures")))
