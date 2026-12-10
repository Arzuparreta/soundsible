"""Saving songs by identity: put them in the library, mark them, and make them playable.

A song is saved as an entry of identity keys (`lib:`, `yt:`, `isrc:`, `mb:`,
`deezer:`, `cat:`) and what it is called, held by the account's
`FavouritesManager`. Nothing is downloaded. A song saved from the catalog
without ever being played has no `yt:` key, so nothing could stream it:
`schedule_resolve` finds its audio in the background, through the same
permanently cached resolver the catalog uses.

The library routes and the commands channel (`shared/main/commands.py`) both
save through here.
"""

from __future__ import annotations

import logging
from typing import Any, Iterable, Optional

from shared import catalog_resolution

logger = logging.getLogger(__name__)


def set_saved(entries: Iterable[dict], saved: bool) -> list[dict]:
    """Save or unsave entries without flipping any (`FavouritesManager.set_saved`); the entries that changed."""
    from shared.presence.realtime import emit_to_user
    from shared.collection.user_cores import get_favourites_manager

    enriched: list = []
    changed = get_favourites_manager().set_saved(list(entries), saved, enriched)
    if saved:
        for entry in changed:
            schedule_resolve(entry)
    if changed or enriched:
        emit_to_user("favourites_updated")
    return changed


def toggle_saved(entry: dict) -> bool:
    """Flip one entry in or out of the library; True when it is now saved. ValueError without identity."""
    from shared.presence.realtime import emit_to_user
    from shared.collection.user_cores import get_favourites_manager

    is_saved = get_favourites_manager().toggle_saved(entry)
    if is_saved:
        schedule_resolve(entry)
    emit_to_user("favourites_updated")
    return is_saved


def set_favourite(entry: dict, favourite: Optional[bool] = None, *, save_if_missing: bool = True) -> bool:
    """Mark, unmark or (with None) toggle a song, saving it first when asked; the resulting mark."""
    from shared.presence.realtime import emit_to_user
    from shared.collection.user_cores import get_favourites_manager

    marked = get_favourites_manager().set_favourite(entry, favourite=favourite, save_if_missing=save_if_missing)
    if marked and not any(isinstance(key, str) and key.startswith("lib:") for key in entry.get("keys", [])):
        schedule_resolve(entry)
    emit_to_user("favourites_updated")
    return marked


def schedule_resolve(entry: dict[str, Any]) -> None:
    """Give a saved song a playable identity in the background, as the account that saved it."""
    keys = [k for k in (entry.get("keys") or []) if isinstance(k, str)]
    if not keys or any(k.startswith("yt:") for k in keys):
        return
    artist = (entry.get("artist") or "").strip()
    title = (entry.get("title") or "").strip()
    if not artist or not title:
        return

    from shared.acquisition.download_pump import get_downloader
    from shared.identity.user_context import current_user_id

    user_id = current_user_id()
    duration = entry.get("duration")
    duration_s = int(duration) if isinstance(duration, (int, float)) and duration > 0 else None
    external_ids = catalog_resolution.recording_ids_from_keys(keys)
    ambiguous = entry.get("recording_ambiguous") is True

    def _resolve():
        from shared.presence.realtime import emit_to_user
        from shared.collection.user_cores import get_favourites_manager
        from shared.identity.user_context import user_context

        try:
            # The whole resolution runs as the account: a downloader built on
            # first use reads the bound account's library settings.
            with user_context(user_id):
                evidence = {"external_ids": external_ids, "recording_ambiguous": ambiguous} if external_ids else {}
                best, _ = catalog_resolution.resolve_candidates(get_downloader, artist, title, duration_s, **evidence)
                video_id = (best or {}).get("id")
                if not video_id or best.get("confidence_reason") in {"ambiguous_recording", "other_version"}:
                    return
                if get_favourites_manager(user_id).update_keys(keys, [f"yt:{video_id}"]):
                    emit_to_user("favourites_updated", user_id=user_id)
        except Exception as exc:  # pragma: no cover — best-effort enrichment
            logger.debug("Saved song resolve failed for %s — %s: %s", artist, title, exc)

    try:
        from shared.acquisition.orchestrator import orchestrator

        orchestrator.submit_background(f"fav_resolve_{keys[0]}", _resolve)
    except Exception as exc:  # pragma: no cover — never block the save
        logger.debug("Could not queue saved song resolve: %s", exc)
