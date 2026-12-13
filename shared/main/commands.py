"""Soundsible's commands: what each verb does to each kind of Ref (`shared.commands`).

| Verb | Ref kinds | Service |
| --- | --- | --- |
| save, unsave | item, catalog_track | `saved_songs` (the collection) |
| save, unsave | artist, album, catalog_artist, catalog_album | `saved_entities` (the bookmarks) |
| favourite, unfavourite | item, catalog_track | `saved_songs` |
| download | item, catalog_track | `download_pump.enqueue`, `catalog_acquisition.save_recording` |
| confirm_catalog_download | catalog_track | `catalog_acquisition.save_recording`, with a reviewed selection |
| download | catalog_album | `catalog_acquisition.download_album` |
| download | episode | `download_pump.enqueue`, described from its feed |
| subscribe, unsubscribe | show | `podcast_subscriptions` |
| set_discovery_learning, reset_discovery_profile | station:discover | `discovery_intelligence` |
| set_autoplay_default | station:playback | `discovery_intelligence` |
| set_podcast_country | station:podcasts | `discovery_intelligence` |
| add_to_playlist | item, catalog_track | `playlists` |
| create_playlist | station:collection | `playlists` |
| update_playlist, duplicate_playlist, delete_playlist | playlist | `playlists` |
| reorder_playlists | station:collection | `playlists` |
| plan | item, catalog_track | `music_plan`, each song given its playable |
| not_interested, less_from_artist, undo_discovery_feedback | discovery_song, discovery_artist, discovery_feedback_undo | `discovery_feedback` |

Everything a handler acts on comes from the Ref and the engine's own records:
a song's title and identifiers from its `catalog_track` id, an episode's from
its feed, an album's tracklist from the catalog. Nothing else a client sends
is trusted.
"""

from __future__ import annotations

from typing import Any, Callable, Optional

from shared import commands, components, pages, refs
from shared.collection.items import recording_collection_keys
from shared.collection.refs import item_id_from_ref, item_ref, storage_id_from_ref
from shared.commands import CommandError, result
from shared.media.media_paths import catalog_recording_ref, catalog_track_ref, catalog_track_source
from shared.music_identity import recording_ids
from shared.refs import Ref
from shared.url_utils import validate_youtube_video_id

PlanBuilder = Callable[[dict], tuple[dict, int]]

# --- Songs ---------------------------------------------------------------------


def _song_source(ref: Ref) -> dict:
    source = catalog_track_source(ref.id)
    if source is None:
        raise CommandError("Unknown song", 404, "unknown_ref")
    return source


def _collection_id(ref: Ref) -> str:
    ident = item_id_from_ref(ref.id)
    if ident is None:
        raise CommandError("Unknown song", 404, "unknown_ref")
    return ident


def _song_entry(ref: Ref) -> dict[str, Any]:
    """The saved-song entry (`saved_songs`) a song Ref names."""
    if ref.kind == "item":
        return {"item_id": _collection_id(ref)}
    source = _song_source(ref)
    if "video_id" in source:
        if not validate_youtube_video_id(source["video_id"]):
            raise CommandError("Unknown song", 404, "unknown_ref")
        keys = [f"yt:{source['video_id']}"]
    else:
        keys = recording_collection_keys({"external_ids": source["evidence"]})
        if not keys:
            raise CommandError("This song has no identity to save", 422, "command_not_applicable")
    entry: dict[str, Any] = {"keys": keys, "title": source["title"], "artist": source["artist"]}
    if source["duration"]:
        entry["duration"] = source["duration"]
    return entry


def _entry_keys(entry: dict) -> list[str]:
    return ([f"item:{entry['item_id']}"] if entry.get("item_id") else []) + list(entry.get("keys") or [])


def _item_of(entry: dict) -> Optional[str]:
    from shared.collection.items import Collection

    return Collection().identify(_entry_keys(entry))


def _set_saved(saved: bool) -> commands.Handler:
    def handler(ref: Ref, args: commands.Args) -> dict:
        from shared.main.collection import saved_songs

        entry = _song_entry(ref)
        changed = saved_songs.set_saved([entry], saved)
        item = _item_of(entry) if saved else None
        return result("done" if changed else "unchanged", item=_item_ref(item, ref))
    return handler


def _set_favourite(marked: bool) -> commands.Handler:
    def handler(ref: Ref, args: commands.Args) -> dict:
        from shared.main.collection import saved_songs

        from shared.collection.user_cores import get_favourites_manager

        entry = _song_entry(ref)
        before = get_favourites_manager().is_favourite_keys(_entry_keys(entry))
        if before is marked:
            return result("unchanged", item=_item_ref(_item_of(entry), ref))
        try:
            saved_songs.set_favourite(entry, marked, save_if_missing=marked)
        except ValueError as exc:
            raise CommandError(str(exc), 422, "command_not_applicable") from exc
        return result("done", item=_item_ref(_item_of(entry), ref))
    return handler


def _item_ref(item_id: Optional[str], ref: Ref) -> Optional[str]:
    converted = item_ref(item_id) if item_id else None
    return str(converted) if converted and converted != ref else None


def _download_song(ref: Ref, args: commands.Args) -> dict:
    from shared.acquisition.download_pump import enqueue
    from shared.identity.user_context import current_user_id

    if ref.kind == "item":
        from shared.collection.items import Collection
        from shared.collection.user_cores import get_item_track, get_library

        item_id = _collection_id(ref)
        if get_item_track(get_library(), item_id) is not None:
            return result("unchanged")
        keys = Collection().keys_of(item_id)
        video = _video_of(keys)
        if video is None:
            raise CommandError("This song has no audio to download yet", 409, "no_audio_source")
        accepted, rejected = enqueue([{"source_type": "youtube_url", "video_id": video,
                                       "identity_keys": [f"item:{item_id}", *keys]}], current_user_id())
        if not accepted:
            raise CommandError(rejected[0]["reason"] if rejected else "Not queued", 422, "download_rejected")
        return result("queued")

    source = _song_source(ref)
    request = {"title": source["title"], "artist": source["artist"], "duration": source["duration"]}
    if "video_id" in source:
        request["confirm_video_id"] = source["video_id"]
        request["identity_keys"] = [f"yt:{source['video_id']}"]
    else:
        request["external_ids"] = source["evidence"]
        if source.get("ambiguous"):
            request["recording_ambiguous"] = True
    return _save_catalog_recording(ref, request)


def _confirm_catalog_download(ref: Ref, args: commands.Args) -> dict:
    from shared.main.catalog.download_review import selected_video

    source = _song_source(ref)
    video_id = selected_video(ref, args.get("download_selection"))
    if video_id is None or "video_id" in source:
        raise CommandError("This version choice has expired or is no longer available. Try downloading the song again.",
                           409, "stale_download_selection")
    return _save_catalog_recording(ref, {
        "title": source["title"], "artist": source["artist"], "duration": source["duration"],
        "external_ids": source["evidence"], "confirm_video_id": video_id,
    })


def _save_catalog_recording(ref: Ref, request: dict) -> dict:
    from shared.main.catalog import acquisition as catalog_acquisition
    from shared.main.catalog.download_review import review_candidates

    answer, status = catalog_acquisition.save_recording(request)
    if answer.get("status") == "queued":
        return result("queued")
    if answer.get("status") == "needs_review":
        return result("needs_review", download_candidates=review_candidates(ref, answer["candidates"]))
    if status == 404:
        raise CommandError("No audio was found for this song", 404, "recording_not_found")
    raise CommandError(answer.get("error") or answer.get("reason") or "The download was not queued",
                       502 if status >= 500 else 422, "download_failed")


def _add_to_playlist(ref: Ref, args: commands.Args) -> dict:
    from shared.main.collection import playlists

    target = args.get("playlist")
    if not isinstance(target, Ref) or target.kind != "playlist":
        raise CommandError("add_to_playlist needs a playlist", 400, "invalid_command")
    try:
        if ref.kind == "item":
            _, item_id, _ = playlists.add_to_playlist(target, item_id=_collection_id(ref))
        else:
            _, item_id, _ = playlists.add_to_playlist(target, entry=_song_entry(ref))
    except playlists.PlaylistError as exc:
        raise CommandError(str(exc), exc.status, "unknown_ref" if exc.status == 404 else "invalid_command") from exc
    return result("done", item=_item_ref(item_id, ref))


def _edit_playlist(verb: str) -> commands.Handler:
    from shared import components
    from shared.main.collection import playlists

    def handler(ref: Ref, args: commands.Args) -> dict:
        if not components.is_component_enabled(components.MAIN_COMPONENT):
            raise CommandError("Playlist editing is unavailable", 422, "command_not_applicable")
        if verb in ("create_playlist", "reorder_playlists") and ref.id != "collection":
            raise CommandError("Unknown collection", 404, "unknown_ref")
        try:
            if verb == "create_playlist":
                _, playlist_id = playlists.create_playlist(args)
                return result("done", item=str(Ref("playlist", playlist_id)))
            if verb == "duplicate_playlist":
                _, playlist_id = playlists.duplicate_playlist(ref, args)
                return result("done", item=str(Ref("playlist", playlist_id)))
            if verb == "update_playlist":
                playlists.update_playlist(ref, args)
            elif verb == "reorder_playlists":
                playlists.reorder_playlists(args, require_snapshot=True)
            else:
                playlists.delete_playlist(ref, args)
        except playlists.PlaylistError as exc:
            code = {404: "unknown_ref", 409: "playlist_conflict"}.get(exc.status, "invalid_command")
            raise CommandError(str(exc), exc.status, code) from exc
        return result("done")

    return handler


# --- Plans ---------------------------------------------------------------------


def _seed(ref: Ref) -> tuple[dict, list[str]]:
    """The plan seed a song Ref names, and the identities that exclude it."""
    if ref.kind == "item":
        from shared.collection.items import Collection
        from shared.collection.user_cores import get_item_track, get_library

        item_id = _collection_id(ref)
        identities = _item_identities(item_id)
        track = get_item_track(get_library(), item_id)
        if track is not None:
            return {"track_id": track.id, "title": track.title, "artist": track.artist}, [track.id, *identities]
        video = _video_of(Collection().keys_of(item_id))
        if video is None:
            raise CommandError("Unknown song", 404, "unknown_ref")
        return {"youtube_id": video, "source": "preview", "id": video}, identities
    source = _song_source(ref)
    seed = {"title": source["title"], "artist": source["artist"], "duration": source["duration"]}
    if "video_id" in source:
        return {**seed, "youtube_id": source["video_id"]}, [source["video_id"]]
    return seed, _evidence_identities(source["evidence"])


def _video_of(keys: list[str]) -> Optional[str]:
    return next((key[3:] for key in keys if key.startswith("yt:") and validate_youtube_video_id(key[3:])), None)


def _evidence_identities(evidence: dict) -> list[str]:
    """A recording's identifiers as the planner excludes them (`music_identity.candidate_keys`)."""
    return [f"music:{field.removesuffix('_id')}:{value}"
            for field, value in recording_ids({"external_ids": evidence}).items()]


# Collection key namespaces (`collection.recording_collection_keys`) and the
# recording identifier each one holds.
_KEY_FIELDS = {"deezer": "deezer_id", "isrc": "isrc", "mb": "musicbrainz_id"}


def _item_identities(item_id: str) -> list[str]:
    """Everything the planner could know a collection item by: its files, its video, its recording."""
    from shared.collection.items import Collection

    collection = Collection()
    keys = collection.keys_of(item_id)
    evidence = {_KEY_FIELDS[space]: value for space, _, value in (key.partition(":") for key in keys)
                if space in _KEY_FIELDS}
    return [item_id, *collection.files_of(item_id),
            *(key[3:] for key in keys if key.startswith("yt:")), *_evidence_identities(evidence)]


def _exclusions(refs: list) -> list[str]:
    identities: list[str] = []
    for ref in refs:
        if ref.kind == "item":
            if item_id := item_id_from_ref(ref.id):
                identities += _item_identities(item_id)
        elif ref.kind == "catalog_track" and (source := catalog_track_source(ref.id)):
            identities += [source["video_id"]] if "video_id" in source else _evidence_identities(source["evidence"])
    return identities


def plan_playable(item: dict) -> Optional[dict]:
    """The playable of one plan item: the collection item it is, its preview, or its description."""
    duration = item.get("duration") if isinstance(item.get("duration"), (int, float)) else None
    if item.get("item_id") or item.get("track_id"):
        item_id = str(item.get("item_id") or item.get("track_id"))
        ref = item_ref(item_id)
        return pages.playable(ref, duration, item_id=item_id) if ref else None
    elif validate_youtube_video_id(str(item.get("youtube_id") or "")):
        keys = [f"yt:{item['youtube_id']}"]
        source_kind = item.get("playback_source_kind")
        ref = catalog_track_ref(item["youtube_id"], str(item.get("title") or ""), str(item.get("artist") or ""),
                                duration, source_kind=source_kind if isinstance(source_kind, str) else None)
    elif item.get("title") and item.get("artist"):
        evidence = {field: value for field, value in (item.get("external_ids") or {}).items()
                    if field in ("deezer_id", "isrc", "musicbrainz_id") and isinstance(value, str)}
        keys = recording_collection_keys({"external_ids": evidence})
        ref = catalog_recording_ref(str(item["title"]), str(item["artist"]), duration, evidence,
                                    ambiguous=item.get("recording_ambiguous") is True)
    else:
        return None
    return pages.playable(ref, duration, collection_keys=keys)


def _planner(build: PlanBuilder) -> commands.Handler:
    def handler(ref: Ref, args: commands.Args) -> dict:
        seed, identities = _seed(ref)
        data = {"intent": args.get("intent") or "radio", "seed": seed, "limit": args.get("limit") or 8,
                "exclude": [*identities, *_exclusions(list(args.get("exclude") or []))]}
        plan, status = build(data)
        if status != 200:
            raise CommandError(plan.get("error") or "No plan", status if status < 500 else 502, "plan_failed")
        for item in plan.get("items") or []:
            if (playable := plan_playable(item)) is not None:
                item["playable"] = playable
        return result("done", plan=plan)
    return handler


# --- Artists and albums -----------------------------------------------------------


def _set_bookmark(saved: bool) -> commands.Handler:
    def handler(ref: Ref, args: commands.Args) -> dict:
        from shared.main.collection import saved_entities
        from shared.presence.realtime import emit_to_user

        try:
            record = saved_entities.bookmark_for_reference(ref)
        except ValueError as exc:
            raise CommandError(str(exc), 404, "unknown_ref") from exc
        keys = set(record["keys"])
        held = any(set(entry["keys"]) & keys for entry in saved_entities.get_entries())
        if held is saved:
            return result("unchanged")
        try:
            saved_entities.set_saved(record, saved)
        except ValueError as exc:
            raise CommandError(str(exc), 422, "command_not_applicable") from exc
        emit_to_user("saved_entities_updated")
        return result("done")
    return handler


def _download_album(ref: Ref, args: commands.Args) -> dict:
    from shared.main.catalog import acquisition as catalog_acquisition, profiles as catalog_profiles
    from shared.main.refs import catalog_album
    from shared.identity.user_context import require_user_id

    named = catalog_album(ref.id)
    if named is None:
        raise CommandError("Unknown album", 404, "unknown_ref")
    deezer_id = named["provider_id"]
    if not deezer_id:
        profile, _ = catalog_profiles.album_profile(named["title"], named["artist"], None,
                                                    named["artist_provider_id"] or "")
        deezer_id = profile.get("deezer_id")
    if not deezer_id:
        raise CommandError("The catalog does not know this album", 404, "recording_not_found")
    try:
        catalog_acquisition.download_album(str(deezer_id), require_user_id())
    except catalog_acquisition.AcquisitionError as exc:
        raise CommandError(str(exc), exc.status if exc.status < 500 else 502, "download_failed") from exc
    return result("queued")


# --- Playback preferences --------------------------------------------------------------


def _set_playback_flag(key: str, message: str) -> commands.Handler:
    def handler(ref: Ref, args: commands.Args) -> dict:
        from shared.main.listening.discovery_intelligence import save_discovery_settings

        if ref.id != "playback":
            raise CommandError(message, 422, "command_not_applicable")
        save_discovery_settings({key: args["enabled"]})
        return result("done")
    return handler


def _remove_download(ref: Ref, _args: commands.Args) -> dict:
    from shared.collection.library_lifecycle import LibraryPersistenceError
    from shared.collection.user_cores import get_library
    from shared.presence.realtime import emit_to_user

    ident = _collection_id(ref)
    try:
        retired = get_library().remove_collection_item(ident, keep_saved=True)
    except ValueError as exc:
        raise CommandError(str(exc), 409, "command_not_applicable") from exc
    except LibraryPersistenceError as exc:
        raise CommandError(str(exc) or "Could not update library", 409, "library_conflict") from exc
    if retired is None:
        raise CommandError("Unknown song", 404, "unknown_ref")
    if not retired:
        return result("unchanged")
    emit_to_user("library_updated")
    return result("done")


def _delete_from_library(ref: Ref, _args: commands.Args) -> dict:
    from shared.collection.library_lifecycle import LibraryPersistenceError
    from shared.collection.user_cores import get_library, get_track_by_id
    from shared.presence.realtime import emit_to_user

    lib = get_library()
    if ref.kind == "file":
        track_id = storage_id_from_ref("file", ref.id)
        track = get_track_by_id(lib, track_id) if track_id else None
        if track is None:
            raise CommandError("Track not found", 404, "unknown_ref")
        if not lib.delete_track(track):
            raise CommandError(getattr(lib, "last_save_error", None) or "Could not delete track", 409, "library_conflict")
        emit_to_user("library_updated")
        return result("done")

    ident = _collection_id(ref)
    try:
        retired = lib.remove_collection_item(ident, keep_saved=False)
    except ValueError as exc:
        raise CommandError(str(exc), 409, "command_not_applicable") from exc
    except LibraryPersistenceError as exc:
        raise CommandError(str(exc) or "Could not update library", 409, "library_conflict") from exc
    if retired is None:
        raise CommandError("Unknown song", 404, "unknown_ref")
    emit_to_user("library_updated")
    return result("done")


def _set_discovery_learning(ref: Ref, args: commands.Args) -> dict:
    from shared.main.listening.discovery_intelligence import save_discovery_settings

    if ref.id != "discover":
        raise CommandError("Use station:discover to save learning settings", 422, "command_not_applicable")
    save_discovery_settings({"learning_enabled": args["enabled"]})
    return result("done")


def _reset_discovery_profile(ref: Ref, args: commands.Args) -> dict:
    from shared.main.listening.discovery_intelligence import reset_discovery_profile

    if ref.id != "discover":
        raise CommandError("Use station:discover to reset recommendation learning", 422, "command_not_applicable")
    reset_discovery_profile()
    return result("done")


# --- Podcasts --------------------------------------------------------------------------


def _set_podcast_country(ref: Ref, args: commands.Args) -> dict:
    from shared.main.listening.discovery_intelligence import save_discovery_settings
    from shared.main.podcasts.regions import valid_podcast_country

    if ref.id != "podcasts":
        raise CommandError("Use station:podcasts to save a storefront", 422, "command_not_applicable")
    country = args.get("country")
    if not valid_podcast_country(country):
        raise CommandError("Unsupported podcast country", 400, "invalid_command")
    save_discovery_settings({"podcast_country": country})
    return result("done")


def _feed_of(ref: Ref) -> str:
    from shared.main.refs import show_feed

    feed = show_feed(ref.id)
    if feed is None:
        raise CommandError("Unknown show", 404, "unknown_ref")
    return feed


def _subscribe(ref: Ref, args: commands.Args) -> dict:
    from shared.main.podcasts import subscriptions
    from shared.collection.user_cores import ensure_library_metadata

    feed = _feed_of(ref)
    _, metadata = ensure_library_metadata()
    if metadata and subscriptions.subscription_for_feed(metadata, feed):
        return result("unchanged")
    try:
        subscriptions.subscribe(feed)
    except subscriptions.SubscriptionError as exc:
        raise CommandError(str(exc), 502 if exc.status == 400 else exc.status, "feed_unavailable") from exc
    return result("done")


def _unsubscribe(ref: Ref, args: commands.Args) -> dict:
    from shared.main.podcasts import subscriptions
    from shared.collection.user_cores import ensure_library_metadata

    feed = _feed_of(ref)
    _, metadata = ensure_library_metadata()
    sub = subscriptions.subscription_for_feed(metadata, feed) if metadata else None
    if sub is None:
        return result("unchanged")
    try:
        subscriptions.unsubscribe(sub["id"])
    except subscriptions.SubscriptionError:
        return result("unchanged")
    return result("done")


def _episode_record(enclosure: str, feed: Optional[str]) -> tuple[dict, dict, Optional[dict]]:
    """``(episode, show, subscription)`` as the feed describes them: what a followed show kept, else the feed's first page."""
    from shared.main.podcasts import subscriptions
    from shared.main.podcasts.rss import fetch_feed_body, parse_feed
    from shared.collection.user_cores import ensure_library_metadata

    _, metadata = ensure_library_metadata()
    sub = subscriptions.subscription_for_feed(metadata, feed) if metadata and feed else None
    show = {"title": (sub or {}).get("title") or "", "image_url": (sub or {}).get("image_url") or ""}
    kept = ((metadata.podcast_episode_cache or {}).get(sub["id"]) or {}).get("episodes") if sub else None
    episode = next((row for row in kept or [] if row.get("enclosure_url") == enclosure), None)
    if episode is None and feed:
        try:
            show, episodes = parse_feed(fetch_feed_body(feed).xml, feed)
            episode = next((row for row in episodes if row.get("enclosure_url") == enclosure), None)
        except Exception:
            episode = None
    return episode or {}, show, sub


def _download_episode(ref: Ref, args: commands.Args) -> dict:
    from shared.acquisition.download_pump import enqueue
    from shared.main.refs import episode_source
    from shared.identity.user_context import current_user_id

    source = episode_source(ref.id)
    if source is None:
        raise CommandError("Unknown episode", 404, "unknown_ref")
    enclosure, feed = source
    episode, show, sub = _episode_record(enclosure, feed)
    accepted, rejected = enqueue([{
        "source_type": "podcast_enclosure",
        "enclosure_url": enclosure,
        "guid": episode.get("guid") or "",
        "title": episode.get("title") or "",
        "show_title": show.get("title") or "",
        "thumbnail_url": episode.get("image") or show.get("image_url") or "",
        "duration_sec": episode.get("duration_sec") or 0,
        "podcast_feed_id": (sub or {}).get("id") or "",
        "podcast_rss_url": feed or "",
    }], current_user_id())
    if not accepted:
        raise CommandError(rejected[0]["reason"] if rejected else "Not queued", 422, "download_rejected")
    return result("queued")


def _feedback(verb: str) -> commands.Handler:
    def handler(ref: Ref, _: commands.Args) -> dict:
        from shared.main.listening import discovery_feedback

        item = discovery_feedback.feedback_target(ref)
        if item is None:
            raise CommandError("Unknown discovery feedback reference", 404, "unknown_ref")
        event_id = discovery_feedback.record_feedback(verb, item)
        return result("done", undo_ref=str(discovery_feedback.undo_ref(event_id))) if event_id else result("unchanged")
    return handler


def _undo_feedback(ref: Ref, _: commands.Args) -> dict:
    from shared.main.listening import discovery_feedback

    if not discovery_feedback.undo_feedback_target(ref):
        raise CommandError("Unknown discovery feedback event", 404, "unknown_ref")
    return result("done")


def register(plan: PlanBuilder) -> None:
    """Install Soundsible's handlers; ``plan`` builds a listening plan (`music_plan.build_music_plan`)."""
    from shared.main.listening import discovery_feedback

    refs.register_kinds(components.MAIN_COMPONENT, discovery_feedback.SONG_REF_KIND,
                        discovery_feedback.ARTIST_REF_KIND, discovery_feedback.UNDO_REF_KIND)
    commands.register("not_interested", discovery_feedback.SONG_REF_KIND, _feedback("not_interested"))
    commands.register("less_from_artist", discovery_feedback.ARTIST_REF_KIND, _feedback("less_from_artist"))
    commands.register("undo_discovery_feedback", discovery_feedback.UNDO_REF_KIND, _undo_feedback)
    for kind in ("item", "catalog_track"):
        commands.register("save", kind, _set_saved(True))
        commands.register("unsave", kind, _set_saved(False))
        commands.register("favourite", kind, _set_favourite(True))
        commands.register("unfavourite", kind, _set_favourite(False))
        commands.register("download", kind, _download_song)
        commands.register("add_to_playlist", kind, _add_to_playlist)
        commands.register("plan", kind, _planner(plan))
    commands.register("create_playlist", "station", _edit_playlist("create_playlist"))
    commands.register("duplicate_playlist", "playlist", _edit_playlist("duplicate_playlist"))
    commands.register("update_playlist", "playlist", _edit_playlist("update_playlist"))
    commands.register("delete_playlist", "playlist", _edit_playlist("delete_playlist"))
    commands.register("reorder_playlists", "station", _edit_playlist("reorder_playlists"))
    for kind in ("artist", "album", "catalog_artist", "catalog_album"):
        commands.register("save", kind, _set_bookmark(True))
        commands.register("unsave", kind, _set_bookmark(False))
    commands.register("confirm_catalog_download", "catalog_track", _confirm_catalog_download)
    commands.register("download", "catalog_album", _download_album)
    commands.register("download", "episode", _download_episode)
    commands.register("set_autoplay_default", "station", _set_playback_flag("autoplay_enabled", "Use station:playback to save the Autoplay default"))
    commands.register("set_volume_leveling", "station", _set_playback_flag("volume_leveling", "Use station:playback to save Volume leveling"))
    commands.register("set_dj_mixing", "station", _set_playback_flag("dj_mixing", "Use station:playback to save DJ mixing"))
    commands.register("remove_download", "item", _remove_download)
    for kind in ("item", "file"):
        commands.register("delete_from_library", kind, _delete_from_library)
    commands.register("set_discovery_learning", "station", _set_discovery_learning)
    commands.register("reset_discovery_profile", "station", _reset_discovery_profile)
    commands.register("set_podcast_country", "station", _set_podcast_country)
    commands.register("subscribe", "show", _subscribe)
    commands.register("unsubscribe", "show", _unsubscribe)
