"""Pages over the account's existing Discover feed and Home release rail."""

from __future__ import annotations

import logging
from collections import defaultdict

from shared import pages
from shared.deezer_catalog import literal_artist_key
from shared.main.listening import discovery_feed
from shared.main.pages import cards

logger = logging.getLogger(__name__)


def _limit(params: pages.Params, default: int, maximum: int) -> int:
    try:
        limit = int(params.get("limit", ""))
    except ValueError:
        limit = default
    return min(maximum, max(4, limit or default))


def _message(key: str, **params: str) -> dict:
    return pages.message("shell", f"searchHome.{key}", **params)


def _track_row(item: dict) -> dict:
    external = dict(item.get("external_ids") or {})
    if item.get("deezer_id") and not external.get("deezer_id"):
        external["deezer_id"] = str(item["deezer_id"])
    return {
        **item,
        "type": "library_track" if item.get("track_id") else "track",
        "source": "library" if item.get("track_id") else "youtube" if external.get("youtube_id") else "deezer",
        "external_ids": external,
    }


def _artist_facts(item: dict) -> tuple[str, str]:
    names = item.get("artists") or []
    name = item["title"] if item.get("type") == "artist" else next(
        (name for name in names if isinstance(name, str) and name.strip()), item.get("artist") or "",
    )
    external = item.get("external_ids") or {}
    raw = item.get("raw") or {}
    artist_id = external.get("deezer_artist_id") or item.get("deezer_artist_id") or raw.get("deezer_artist_id")
    return name.strip(), str(artist_id or "")


def _artist_aliases(items: list[dict]) -> dict[str, tuple[str, str]]:
    candidates = defaultdict(set)
    canonical_names = {}
    for item in items:
        name, artist_id = _artist_facts(item)
        if name and artist_id:
            candidates[literal_artist_key(name)].add(artist_id)
            if artist_id not in canonical_names or item.get("type") == "artist":
                canonical_names[artist_id] = name
    unique = ((name, next(iter(ids))) for name, ids in candidates.items() if len(ids) == 1)
    return {name: (canonical_names[artist_id], artist_id) for name, artist_id in unique}


def _feedback(card: dict, item: dict, aliases: dict[str, tuple[str, str]], *, dismiss: bool) -> None:
    from shared.main.listening.discovery_feedback import feedback_ref

    if dismiss and (ref := feedback_ref(item)):
        card["feedback_ref"] = str(ref)
        card["actions"].append("not_interested")
    name, artist_id = _artist_facts(item)
    canonical = aliases.get(literal_artist_key(name))
    if canonical and (not artist_id or canonical[1] == artist_id):
        name, artist_id = canonical
    facts = {"artist": name, "deezer_artist_id": artist_id}
    if ref := feedback_ref(facts, artist=True):
        card["feedback_artist_ref"] = str(ref)
        card["actions"].append("less_from_artist")


def _entity(item: dict, *, release: bool, feedback: bool, aliases: dict[str, tuple[str, str]]) -> dict | None:
    name, artist_id = _artist_facts(item)
    external = item.get("external_ids") or {}
    is_artist = item.get("type") == "artist"
    if is_artist:
        card = cards.artist(name, provider_id=artist_id or None, picture=item.get("cover"), facts=item)
    else:
        card = cards.album(item.get("title") or "", artist_name=item.get("artist") or "",
                           provider_id=external.get("deezer_album_id"), artist_provider_id=artist_id or None,
                           cover=item.get("cover"), date=item.get("release_date"), facts=item)
    if card is None:
        return None
    if release and item.get("is_new"):
        card["badges"].append("new")
    reason = (item.get("reason_artist") or "").strip()
    if reason and literal_artist_key(reason) != literal_artist_key(name):
        card["note"] = _message("similarTo", artist=reason)
    if feedback:
        _feedback(card, item, aliases, dismiss=False)
    return card


def _browse_section(spec: dict, *, feedback: bool, aliases: dict[str, tuple[str, str]]) -> dict | None:
    section_id = spec["id"]
    popular = spec.get("popular", False)
    title = {
        "artists": "popularArtists" if popular else "artists",
        "albums": "popularAlbums" if popular else "albums",
        "new_releases": "newReleases",
        "release_radar": "releaseRadar",
    }.get(section_id)
    if title is None:
        return None
    members = [
        card for item in spec["items"]
        if (card := _entity(item, release=section_id in {"release_radar", "new_releases"},
                            feedback=feedback, aliases=aliases))
    ]
    layout = "grid_round" if section_id == "artists" else "rail"
    return pages.section(section_id, layout, members, title=_message(title))


def _track_section(spec: dict, by_id: dict[str, dict]) -> dict | None:
    title_params = spec.get("title_params") or {}
    title_key = spec.get("title_key")
    if title_key == "more_like" and (artist := title_params.get("artist")):
        title = _message("moreLike", artist=artist)
    elif title_key == "explore_from" and (track := title_params.get("title")):
        title = _message("exploreFrom", title=track)
    else:
        title = _message("songs")

    note_key = {"because_listen": "reasonMoreLike", "explore_connections": "reasonExploreFrom"}.get(
        spec.get("reason_key")
    ) or {"more_like": "reasonMoreLike", "explore_from": "reasonExploreFrom"}.get(title_key)
    members = [by_id[key] for key in dict.fromkeys(spec["item_ids"]) if key in by_id]
    return pages.section(spec["id"], "rows", members, title=title, note=_message(note_key) if note_key else None)


def _page(kind: str, body: dict, sections: list) -> dict:
    page = pages.page(kind, None, sections, partial=bool(body.get("browse_error")))
    if "generated_at" in body:
        page["generated_at"] = body["generated_at"]
    page["revalidating"] = bool(body.get("revalidating"))
    return page


def discover(params: pages.Params) -> dict:
    body, status = discovery_feed.read_feed(_limit(params, 10, 16), refresh_requested=params.get("refresh") == "1")
    if status != 200:
        raise pages.PageUnavailable(body.get("error") or "Discovery feed unavailable", status)

    rows = body.get("items") or []
    browse = body.get("browse_sections") or []
    aliases = _artist_aliases([*rows, *(item for spec in browse for item in spec["items"])])
    feedback = (body.get("profile") or {}).get("learning_enabled", True)
    annotated = cards.with_account({"items": [_track_row(row) for row in rows]})["items"]
    by_id = {}
    for original, row in zip(rows, annotated):
        if card := cards.song(row):
            if feedback and original.get("recommendation_identity"):
                _feedback(card, original, aliases, dismiss=True)
            by_id[row["id"]] = card

    shelves = [_track_section(spec, by_id) for spec in body.get("sections") or []]
    if not any(shelves) and by_id:
        shelves = [pages.section("songs", "rows", list(by_id.values())[:10], title=_message("songs"))]
    entities = [_browse_section(spec, feedback=feedback, aliases=aliases) for spec in browse]
    page = _page("discover", body, [*entities, *shelves])
    if not page["revalidating"]:
        if not page["sections"] and not page["partial"]:
            page["notice"] = pages.message("main", "searchHome.empty")
        elif body.get("needs_seed") and not any(shelves) and all(spec.get("popular") for spec in browse):
            page["notice"] = pages.message("main", "searchHome.coldHint")
    return page


def new_releases(params: pages.Params) -> dict:
    try:
        body = discovery_feed.build_home_new_releases(limit=_limit(params, 12, 24), refresh=params.get("refresh") == "1")
    except Exception as exc:
        logger.warning("Home new releases failed: %s", exc)
        return _page("new_releases", {"browse_error": True}, [])
    spec = {"id": "new_releases", "items": body.get("items") or []}
    return _page("new_releases", body, [_browse_section(spec, feedback=False, aliases={})])
