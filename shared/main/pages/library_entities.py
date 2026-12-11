"""Pages for the exact library artist and album references in saved bookmarks."""

from shared import pages
from shared.collection.refs import file_ref
from shared.collection.user_cores import refreshed_library
from shared.main.collection.saved_entities import library_bookmark
from shared.main.pages import cards
from shared.media.media_paths import artwork_path
from shared.refs import Ref


def build(ref: Ref, _params: pages.Params) -> dict:
    db = refreshed_library().db
    if db is None:
        raise pages.PageUnavailable("Library index unavailable", 503)
    artist = ref.kind == "artist"
    entity = db.get_artist(ref.id) if artist else db.get_album(ref.id)
    if not entity:
        raise pages.PageUnavailable("Library artist or album not found")
    tracks = db.get_tracks_by_artist_id(ref.id) if artist else db.get_tracks_by_album_id(ref.id)
    track_cards = []
    for track in tracks:
        item_id = track.item_id or track.id
        card = cards.song({"type": "library_track", "item_id": item_id, "title": track.title,
                           "artist": track.artist, "duration": track.duration})
        if card is None:
            continue
        if exact := file_ref(track.id):
            card["playable"] = pages.playable(exact, track.duration, item_id=item_id)
            card["artwork"] = artwork_path(exact)
        track_cards.append(card)

    bookmark = library_bookmark(ref, entity)
    cover = file_ref(entity["cover_track_id"]) if entity.get("cover_track_id") else None
    header = pages.header(bookmark["name"], subtitle=bookmark["artist"],
                          artwork=artwork_path(cover) if cover else None, date=entity.get("year"),
                          actions=("save",), collection_keys=bookmark["keys"])
    return pages.page(ref.kind, bookmark["name"], [pages.section("tracks", "rows", track_cards)],
                      ref=ref, header=header)
