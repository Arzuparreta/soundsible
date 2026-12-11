"""HTTP API routes for Soundsible Classic (`/api/classic/*`)."""

from __future__ import annotations

import logging
import random
from typing import Any

from flask import Blueprint, jsonify, request

from shared import components
from shared.classic import audio, interpretations, library, resolver
from shared.classic.catalogue import get_catalogue_store, select_work_title
from shared.classic.seed_data import GENRES
from shared.acquisition.download_pump import get_downloader
from shared.identity.hardening import rate_limit
from shared.identity.user_context import current_user_id

logger = logging.getLogger(__name__)

classic_bp = Blueprint("classic", __name__, url_prefix="")


@classic_bp.before_request
def _require_classic_enabled():
    if not components.is_component_enabled(components.CLASSIC_COMPONENT):
        return jsonify({
            "error": "Soundsible Classic is not installed on this station",
            "code": "component_not_installed",
        }), 503
    return None


def _lang_and_original_pref() -> tuple[str, bool]:
    lang = (request.args.get("lang") or request.headers.get("Accept-Language") or "en").split(",")[0].strip() or "en"
    prefer_original = False
    if request.args.get("original") in ("1", "true", "yes"):
        prefer_original = True
    elif current_user_id():
        try:
            prefs = library.get_classic_library_store().get_preferences()
            prefer_original = prefs.get("title_language_mode") == "original"
        except Exception:
            pass
    return lang, prefer_original


def _library_snapshot(store: Any = None) -> dict[str, Any]:
    """The listener's library as the catalogue describes it now, in their language."""
    store = store or library.get_classic_library_store()
    cat = get_catalogue_store()
    try:
        library.reconcile_soundsible_import(cat, store=store)
    except Exception:
        logger.warning("Classic library: could not identify imported recordings again", exc_info=True)
    snapshot = store.get_library_snapshot()
    lang, prefer_original = _lang_and_original_pref()
    return library.hydrate_library_snapshot(
        snapshot, cat, lang=lang, prefer_original=prefer_original,
    )


def _spread_by_composer(works: list[dict[str, Any]], limit: int) -> list[dict[str, Any]]:
    """At most one work per composer per round, so one prolific composer cannot fill a shelf."""
    rounds: dict[str, list[dict[str, Any]]] = {}
    for work in works:
        rounds.setdefault(work["composer_id"], []).append(work)
    out: list[dict[str, Any]] = []
    while len(out) < limit and any(rounds.values()):
        for bucket in rounds.values():
            if bucket and len(out) < limit:
                out.append(bucket.pop(0))
    return out


@classic_bp.route("/api/classic/home", methods=["GET"])
@rate_limit("classic_read", limit=120, window_sec=60)
def classic_home():
    lang, prefer_original = _lang_and_original_pref()
    cat = get_catalogue_store()
    composers = cat.list_composers(recommended_only=True, limit=200)
    periods = []
    for epoch in cat.list_epochs():
        members = [c for c in cat.list_composers(epoch=epoch, limit=200)]
        if not members:
            continue
        lead = next((c for c in members if c.get("portrait_url")), members[0])
        periods.append({
            "epoch": epoch,
            "composer_count": len(members),
            "portrait_url": lead.get("portrait_url"),
            "lead_composer_id": lead["id"],
        })
    essential = cat.list_works(popular_only=True, lang=lang, prefer_original=prefer_original, limit=300)
    history: list[dict[str, Any]] = []
    if current_user_id():
        try:
            seen: set[str] = set()
            for entry in library.get_classic_library_store().list_history(limit=60):
                if entry["work_id"] in seen:
                    continue
                seen.add(entry["work_id"])
                history.append(entry)
                if len(history) == 12:
                    break
            history = library.hydrate_library_snapshot(
                {"history": history}, cat, lang=lang, prefer_original=prefer_original,
            )["history"]
        except Exception:
            history = []
    return jsonify({
        "periods": periods,
        "genres": list(GENRES),
        "composers": [c for c in composers if c.get("popular")][:24] or composers[:24],
        "essential_works": _spread_by_composer(essential, 24),
        "recent_history": history,
    })


@classic_bp.route("/api/classic/search", methods=["GET"])
@rate_limit("classic_search", limit=120, window_sec=60)
def classic_search():
    query = (request.args.get("q") or "").strip()
    lang, prefer_original = _lang_and_original_pref()
    live = request.args.get("live") in ("1", "true", "yes")
    limit = min(50, max(1, request.args.get("limit", type=int) or 25))
    cat = get_catalogue_store()
    return jsonify(
        cat.search_catalogue(
            query,
            lang=lang,
            prefer_original=prefer_original,
            live_musicbrainz=live,
            limit=limit,
        )
    )


@classic_bp.route("/api/classic/composers", methods=["GET"])
@rate_limit("classic_read", limit=120, window_sec=60)
def classic_composers():
    cat = get_catalogue_store()
    epoch = (request.args.get("epoch") or "").strip() or None
    query = (request.args.get("q") or "").strip() or None
    popular = request.args.get("popular") in ("1", "true", "yes")
    order = "chronological" if request.args.get("order") == "chronological" else "featured"
    return jsonify({
        "epochs": cat.list_epochs(),
        "composers": cat.list_composers(epoch=epoch, query=query, popular_only=popular, order=order, limit=500),
    })


@classic_bp.route("/api/classic/composers/<path:composer_id>/works", methods=["GET"])
@rate_limit("classic_read", limit=120, window_sec=60)
def classic_composer_works(composer_id: str):
    lang, prefer_original = _lang_and_original_pref()
    cat = get_catalogue_store()
    composer = cat.get_composer(composer_id, live_fallback=False)
    if not composer:
        return jsonify({"error": "Composer not found"}), 404
    genre = (request.args.get("genre") or "").strip() or None
    query = (request.args.get("q") or "").strip() or None
    limit = min(200, max(1, request.args.get("limit", type=int) or 60))
    offset = max(0, request.args.get("offset", type=int) or 0)
    works = cat.list_works(
        composer_id=composer["id"],
        genre=genre,
        query=query,
        lang=lang,
        prefer_original=prefer_original,
        limit=limit,
        offset=offset,
    )
    return jsonify({
        "works": works,
        "total": cat.count_works(composer_id=composer["id"], genre=genre, query=query),
        "offset": offset,
    })


@classic_bp.route("/api/classic/composers/<path:composer_id>", methods=["GET"])
@rate_limit("classic_read", limit=120, window_sec=60)
def classic_composer_detail(composer_id: str):
    lang, prefer_original = _lang_and_original_pref()
    enrich = request.args.get("enrich") in ("1", "true", "yes")
    cat = get_catalogue_store()
    composer = cat.get_composer(
        composer_id,
        lang=lang,
        prefer_original=prefer_original,
        enrich_wikidata=enrich,
        with_works=True,
    )
    if not composer:
        return jsonify({"error": "Composer not found"}), 404
    return jsonify(composer)


@classic_bp.route("/api/classic/works/<path:work_id>", methods=["GET"])
@rate_limit("classic_read", limit=120, window_sec=60)
def classic_work_detail(work_id: str):
    lang, prefer_original = _lang_and_original_pref()
    cat = get_catalogue_store()
    work = cat.get_work(work_id, lang=lang, prefer_original=prefer_original)
    if not work:
        return jsonify({"error": "Work not found"}), 404
    return jsonify(work)


@classic_bp.route("/api/classic/works/<path:work_id>/interpretations", methods=["GET"])
@rate_limit("classic_interpretations", limit=60, window_sec=60)
def classic_work_interpretations(work_id: str):
    lang, prefer_original = _lang_and_original_pref()
    force = request.args.get("refresh") in ("1", "true", "yes")
    cat = get_catalogue_store()
    work = cat.get_work(work_id, lang=lang, prefer_original=prefer_original)
    if not work:
        return jsonify({"error": "Work not found"}), 404
    composer = work.get("composer") or cat.get_composer(work["composer_id"], live_fallback=False) or {}
    payload = interpretations.fetch_work_interpretations(work, composer, catalogue=cat, force_refresh=force)
    # Look for the audio of the first complete recordings nobody has checked,
    # so the list leads with recordings that play (C46).
    played = {**work, "movements": payload["movements"]} if payload.get("movements") else work
    audio.checks.start(played, payload.get("recordings") or [], catalogue=cat, get_downloader=get_downloader)
    payload["recordings"] = audio.checks.attach(payload.get("recordings") or [], catalogue=cat)
    return jsonify(payload)


def _find_recording(cat: Any, recording_id: str, work_id: str | None = None):
    found = cat.find_cached_recording(recording_id)
    if found:
        found_wid, rec = found
        work = cat.get_work(found_wid)
        if work:
            return work, rec
    if work_id:
        work = cat.get_work(work_id)
        if work:
            composer = work.get("composer") or {}
            interps = interpretations.fetch_work_interpretations(work, composer, catalogue=cat)
            for rec in interps.get("recordings") or []:
                if rec.get("id") == recording_id:
                    return work, rec
    uid = current_user_id()
    if uid:
        try:
            snap = library.get_classic_library_store(uid).get_library_snapshot()
            for rec in snap.get("recordings") or []:
                if rec.get("id") == recording_id:
                    wid = rec.get("work_id") or work_id
                    work = cat.get_work(wid) if wid else None
                    if work:
                        return work, rec
        except Exception:
            pass
    return None, None


@classic_bp.route("/api/classic/recordings/<path:recording_id>", methods=["GET"])
@rate_limit("classic_read", limit=120, window_sec=60)
def classic_recording_detail(recording_id: str):
    cat = get_catalogue_store()
    work_id = request.args.get("work_id")
    work, rec = _find_recording(cat, recording_id, work_id=work_id)
    if not rec or not work:
        return jsonify({"error": "Recording not found"}), 404
    lang, prefer_original = _lang_and_original_pref()
    work.update(select_work_title(work, lang=lang, prefer_original=prefer_original))
    resolution = cat.get_release_resolution(recording_id)
    traces = cat.list_traces(recording_id=recording_id, limit=15)
    return jsonify({
        "recording": rec,
        "work": work,
        "resolution": resolution,
        "traces": traces,
    })


@classic_bp.route("/api/classic/recordings/<path:recording_id>/resolve", methods=["POST"])
@rate_limit("classic_resolve", limit=40, window_sec=60)
def classic_recording_resolve(recording_id: str):
    data = request.get_json(silent=True) or {}
    cat = get_catalogue_store()
    work, rec = _find_recording(cat, recording_id, work_id=data.get("work_id"))
    if not rec or not work:
        return jsonify({"error": "Recording not found"}), 404
    res = resolver.resolve_recording(
        work,
        rec,
        catalogue=cat,
        get_downloader=get_downloader,
        force=bool(data.get("force")),
        release_id=data.get("release_id"),
    )
    return jsonify(res)


@classic_bp.route("/api/classic/recordings/<path:recording_id>/resolve-choice", methods=["POST"])
@rate_limit("classic_resolve", limit=40, window_sec=60)
def classic_recording_resolve_choice(recording_id: str):
    data = request.get_json(silent=True) or {}
    choice = str(data.get("choice") or "").strip()
    if not choice:
        return jsonify({"error": "choice is required"}), 400
    cat = get_catalogue_store()
    work, rec = _find_recording(cat, recording_id, work_id=data.get("work_id"))
    if not rec or not work:
        return jsonify({"error": "Recording not found"}), 404
    try:
        res = resolver.apply_q2_choice(
            work,
            rec,
            choice=choice,
            payload=data,
            catalogue=cat,
            get_downloader=get_downloader,
        )
    except ValueError as exc:
        return jsonify({"error": str(exc)}), 400
    return jsonify(res)


@classic_bp.route("/api/classic/performers/<path:performer_id>", methods=["GET"])
@rate_limit("classic_read", limit=120, window_sec=60)
def classic_performer_detail(performer_id: str):
    cat = get_catalogue_store()
    perf = cat.get_performer(performer_id)
    if not perf:
        return jsonify({"error": "Performer not found"}), 404
    lang, prefer_original = _lang_and_original_pref()
    for item in perf.get("appearances") or []:
        w = cat.get_work(item["work_id"], lang=lang, prefer_original=prefer_original, live_fallback=False)
        if w:
            item["work"] = w
    return jsonify(perf)


@classic_bp.route("/api/classic/library", methods=["GET"])
@rate_limit("classic_read", limit=120, window_sec=60)
def classic_library_get():
    return jsonify(_library_snapshot())


@classic_bp.route("/api/classic/library/save", methods=["POST", "DELETE"])
@rate_limit("classic_write", limit=60, window_sec=60)
def classic_library_save():
    data = request.get_json(silent=True) or {}
    kind = str(data.get("kind") or "").strip()
    store = library.get_classic_library_store()
    if request.method == "DELETE":
        item_id = str(data.get("id") or "").strip()
        if not kind or not item_id:
            return jsonify({"error": "kind and id are required"}), 400
        try:
            store.remove_item(kind, item_id)
        except ValueError as exc:
            return jsonify({"error": str(exc)}), 400
        return jsonify({"status": "removed", "library": _library_snapshot(store)})

    item = data.get("item")
    if not kind or not isinstance(item, dict) or not item.get("id"):
        return jsonify({"error": "kind and item with id are required"}), 400
    try:
        store.save_item(kind, item)
    except ValueError as exc:
        return jsonify({"error": str(exc)}), 400
    return jsonify({"status": "saved", "library": _library_snapshot(store)})


@classic_bp.route("/api/classic/library/playlists", methods=["GET", "POST"])
@rate_limit("classic_write", limit=60, window_sec=60)
def classic_playlists():
    store = library.get_classic_library_store()
    if request.method == "GET":
        return jsonify({"playlists": store.list_playlists()})
    data = request.get_json(silent=True) or {}
    try:
        created = store.create_playlist(data.get("name"), data.get("description") or "")
    except ValueError as exc:
        return jsonify({"error": str(exc)}), 400
    return jsonify(created), 201


@classic_bp.route("/api/classic/library/playlists/<playlist_id>", methods=["DELETE"])
@rate_limit("classic_write", limit=40, window_sec=60)
def classic_playlist_delete(playlist_id: str):
    store = library.get_classic_library_store()
    store.delete_playlist(playlist_id)
    return jsonify({"status": "deleted"})


@classic_bp.route("/api/classic/library/playlists/<playlist_id>/items", methods=["POST", "DELETE"])
@rate_limit("classic_write", limit=60, window_sec=60)
def classic_playlist_items(playlist_id: str):
    data = request.get_json(silent=True) or {}
    store = library.get_classic_library_store()
    if request.method == "DELETE":
        item_id = str(data.get("item_id") or "").strip()
        if not item_id:
            return jsonify({"error": "item_id is required"}), 400
        store.remove_playlist_item(playlist_id, item_id)
        return jsonify({"status": "removed", "playlists": store.list_playlists()})
    if not data.get("work_id"):
        return jsonify({"error": "work_id is required"}), 400
    try:
        added = store.add_playlist_item(playlist_id, data)
    except ValueError as exc:
        return jsonify({"error": str(exc)}), 404
    return jsonify(added), 201


@classic_bp.route("/api/classic/library/history", methods=["POST"])
@rate_limit("classic_write", limit=120, window_sec=60)
def classic_library_history():
    data = request.get_json(silent=True) or {}
    if not data.get("work_id"):
        return jsonify({"error": "work_id is required"}), 400
    store = library.get_classic_library_store()
    store.record_history(data)
    return jsonify({"status": "recorded"})


@classic_bp.route("/api/classic/import/soundsible", methods=["GET", "POST"])
@rate_limit("classic_import", limit=20, window_sec=60)
def classic_import_soundsible():
    cat = get_catalogue_store()
    if request.method == "GET":
        return jsonify(library.preview_soundsible_import(cat))
    data = request.get_json(silent=True) or {}
    return jsonify(
        library.apply_soundsible_import(
            cat,
            work_ids=data.get("work_ids"),
            playlist_names=data.get("playlist_names"),
        )
    )


@classic_bp.route("/api/classic/preferences", methods=["GET", "PUT"])
@rate_limit("classic_write", limit=60, window_sec=60)
def classic_preferences():
    store = library.get_classic_library_store()
    if request.method == "GET":
        return jsonify(store.get_preferences())
    data = request.get_json(silent=True) or {}
    return jsonify(store.update_preferences(data))


@classic_bp.route("/api/classic/traces", methods=["GET"])
@rate_limit("classic_read", limit=60, window_sec=60)
def classic_traces():
    cat = get_catalogue_store()
    work_id = (request.args.get("work_id") or "").strip() or None
    recording_id = (request.args.get("recording_id") or "").strip() or None
    limit = min(100, max(1, request.args.get("limit", type=int) or 30))
    return jsonify({"traces": cat.list_traces(work_id=work_id, recording_id=recording_id, limit=limit)})


@classic_bp.route("/api/classic/traces/<path:trace_id>", methods=["GET"])
@rate_limit("classic_read", limit=60, window_sec=60)
def classic_trace_detail(trace_id: str):
    cat = get_catalogue_store()
    trace = cat.get_trace(trace_id)
    if not trace:
        return jsonify({"error": "Trace not found"}), 404
    return jsonify(trace)


@classic_bp.route("/api/classic/radio", methods=["GET"])
@rate_limit("classic_read", limit=60, window_sec=60)
def classic_radio():
    """Return a programme of whole works for a composer or historical epoch (C11)."""
    lang, prefer_original = _lang_and_original_pref()
    cat = get_catalogue_store()
    composer_id = (request.args.get("composer_id") or "").strip() or None
    epoch = (request.args.get("epoch") or "").strip() or None
    works = cat.list_works(
        composer_id=composer_id,
        epoch=epoch,
        essential_only=True,
        lang=lang,
        prefer_original=prefer_original,
        limit=60,
    ) or cat.list_works(
        composer_id=composer_id,
        epoch=epoch,
        lang=lang,
        prefer_original=prefer_original,
        limit=60,
    )
    random.shuffle(works)
    return jsonify({
        "seed": {"composer_id": composer_id, "epoch": epoch},
        "works": works[:10],
    })
