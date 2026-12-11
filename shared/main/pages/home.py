"""The home Page: what the account added last, its playlists and the shows it follows.

Home is the root a car or a watch browses from, so it holds only what is the
account's and changes without anyone asking: the songs added most recently,
the playlists in their order, the shows followed. Each card opens a Page or a
collection screen the client draws from Sync; nothing here repeats a
collection screen (all songs, favourites), because a client already holds
those.
"""

from __future__ import annotations

from shared import pages
from shared.main.pages import cards
from shared.collection.models import PLAYLIST_IDS

RECENT = 20


def build(params: pages.Params) -> dict:
    from shared.collection.items import Collection
    from shared.collection.user_cores import get_library

    lib = get_library()
    lib.refresh_if_stale()
    if lib.db is None:
        return pages.page("home", None, [])
    snapshot = Collection(lib.db).snapshot()
    music = [item for item in snapshot["items"]
             if item.get("media_kind") != "podcast_episode" and item.get("in_library", True)]
    recent = [cards.collection_song(item) for item in music[:RECENT]]
    playlist_ids = (snapshot.get("settings") or {}).get(PLAYLIST_IDS) or {}
    playlists = [cards.playlist(playlist_ids[name], name) for name in snapshot["playlists"] if name in playlist_ids]
    shows = [cards.show(sub.get("rss_url"), sub.get("title") or "", author=sub.get("author") or "",
                        image=sub.get("image_url"), subscribed=True)
             for sub in snapshot.get("podcast_subscriptions") or []
             if isinstance(sub, dict) and sub.get("rss_url")]
    return pages.page("home", None, [
        pages.section("recently_added", "rail", [card for card in recent if card],
                      title=pages.message("main", "library.albumSort.newest"), total=len(music)),
        pages.section("playlists", "rail", playlists, title=pages.message("main", "library.playlists")),
        pages.section("shows", "rail", [card for card in shows if card], title=pages.message("main", "podcasts.yourShows")),
    ])
