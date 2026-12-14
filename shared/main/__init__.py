"""Soundsible, the music product: its component registration.

The base engine (`shared/`) imports this package only through
`shared.components.register_products`. Registering mounts Soundsible's routes,
starts and stops its DJ analysis process with the engine, and installs its
handlers on the base's extension points (`shared.product_hooks`).
"""

from __future__ import annotations

from shared import components, product_hooks


def _blueprints():
    from shared.main.routes.car import car_bp
    from shared.main.routes.catalog import catalog_bp
    from shared.main.routes.community import community_bp
    from shared.main.routes.discovery import discovery_bp
    from shared.main.routes.library import library_bp
    from shared.main.routes.library_catalog import library_catalog_bp
    from shared.main.routes.migration import migration_bp
    from shared.main.routes.podcasts import podcasts_bp
    from shared.main.routes.subsonic import subsonic_bp
    from shared.main.routes.subsonic_access import subsonic_access_bp

    # `/rest` is not under `/api`, so `_bind_request_user` leaves it anonymous
    # on purpose: the Subsonic surface carries its own credentials and binds
    # the account itself.
    return [
        library_bp,
        library_catalog_bp,
        discovery_bp,
        catalog_bp,
        podcasts_bp,
        migration_bp,
        car_bp,
        community_bp,
        subsonic_access_bp,
        subsonic_bp,
    ]


def _start() -> None:
    from shared.main.dj.store import start_analysis_process

    # Measurements never run in the engine process: see shared/main/dj/worker.py.
    start_analysis_process()


def _stop() -> None:
    from shared.main.dj.store import stop_analysis_process

    stop_analysis_process()


def _request_rates():
    from shared.main.dj.session import request_rates

    return request_rates()


def _preview_ready(video_id, path) -> None:
    from shared.main.dj.session import preview_ready

    preview_ready(video_id, path)


def _rank(rows, *, source):
    from shared.main.listening.discovery_intelligence import rank_recommendation_rows

    return rank_recommendation_rows(rows, source=source)


def _episode_audio(ident):
    from shared.main.routes.podcasts import episode_audio

    return episode_audio(ident)


def _remote_image(url):
    from shared.main.routes.podcasts import draw_remote_artwork

    return draw_remote_artwork(url)


def _music_plan(data):
    from shared.main.listening.music_plan import station_plan

    return station_plan(data, resolved_exclusions=True)


def _sync_cursor():
    from shared.main.collection import sync
    from shared.collection.user_cores import get_library

    return sync.cursor(get_library())


def _sync_document(cursor):
    from shared.main.collection import sync
    from shared.collection.user_cores import get_library

    return sync.document(get_library(), cursor)


def register() -> components.ComponentSpec:
    """Register `soundsible-main` with the base component registry."""
    product_hooks.register_request_context(_request_rates)
    product_hooks.register_media("episode", audio=_episode_audio)
    product_hooks.register_media_image(_remote_image)
    product_hooks.register_preview_ready(_preview_ready)
    product_hooks.register_recommendation_ranker(_rank)
    product_hooks.register_sync(cursor=_sync_cursor, document=_sync_document)
    from shared.main import commands, pages

    pages.register()
    commands.register(plan=_music_plan)
    return components.register_component(
        components.ComponentSpec(
            id=components.MAIN_COMPONENT,
            name="Soundsible",
            description="Song, album, and artist library, Discover, Auto DJ, podcasts, Live, OpenSubsonic, and the /player/ web app.",
            required=False,
            web_path="/player/",
            api_prefix="/api",
            blueprints=_blueprints,
            on_start=_start,
            on_stop=_stop,
            capabilities=(
                "search", "youtube_search_pages", "discover", "discovery_pages", "discovery_settings", "listening_events", "radio", "autoplay",
                "autoplay_settings", "dj", "podcasts", "podcast_directory", "podcast_country_settings",
                "live", "lyrics", "lyrics_read", "playlist_editing", "playlist_reordering", "playlist_artwork",
                "playlist_duplication",
                "track_metadata_editing", "playback_settings", "library_maintenance",
                "subsonic_access", "library_migration",
            ),
        )
    )
