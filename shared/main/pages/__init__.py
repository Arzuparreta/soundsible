"""Soundsible's Pages: home, search, a catalog artist or album, a podcast show.

Each module composes one page from the services that own its content; the
cards they share are in `cards.py`. `register()` installs the builders in the
base page registry (`shared.pages`), which the pages channel serves
(`shared/api/v1/pages.py`).
"""

from __future__ import annotations


def register() -> None:
    from shared import components, pages, refs
    from shared.main.pages import catalog, discovery, home, library_entities, podcast_directory, podcasts, search

    refs.register_kinds(components.MAIN_COMPONENT, "podcast_chart_episode")
    pages.register_named("podcasts", podcast_directory.build)
    pages.register_kind("podcast_chart_episode", podcast_directory.episode)
    pages.register_named("home", home.build)
    pages.register_named("discover", discovery.discover)
    pages.register_named("new_releases", discovery.new_releases)
    pages.register_named("search", search.build)
    pages.register_named("catalog_artist", catalog.named_artist)
    pages.register_named("catalog_album", catalog.named_album)
    pages.register_named("show", podcasts.named_show)
    pages.register_kind("catalog_artist", catalog.artist_page)
    pages.register_kind("catalog_album", catalog.album_page)
    pages.register_kind("artist", library_entities.build)
    pages.register_kind("album", library_entities.build)
    pages.register_kind("show", podcasts.show_page)
