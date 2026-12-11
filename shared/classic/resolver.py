"""A Classic recording's audio on YouTube Music (C8, C19, C45).

A recording is a run of tracks of one work on a Deezer release. Its audio is a
YouTube Music album holding those same tracks. Each release track is paired
with the one upload that is it (:func:`shared.identification.assign`),
compared dimension by dimension:

``work``
    The upload is identified as the work, or states enough of it
    (:meth:`WorkIdentifier.relate`). An upload identified as another work
    conflicts: ``New World Symphony (Largo)`` is not a movement of
    Tchaikovsky's Fifth, whatever its running time.
``movement``
    The movement the upload names, against the release track's.
``duration``
    The two running times (:data:`shared.identification.SAME_AUDIO`).
``title``
    The release track's words, which an album of the same release repeats.

A pair needs its running time together with the work, the movement or the
title: a running time alone never pairs an upload. The album plays the
recording when every track is paired; a partial match keeps only the pairs it
found, so the listener's "only the missing movements" choice never plays
another work in their place.
"""

from __future__ import annotations

import logging
from typing import Any, Callable, Optional

from shared.media import preview_cache, preview_streams
from shared.classic.catalogue import AUDIO_MATCH_VERSION
from shared.classic.identification import WorkIdentifier, assign_movement
from shared.classic.traces import record_trace
from shared.downloader.youtube.search import (
    extract_ytmusic_album,
    search_match_candidates,
    search_whole_work_videos,
    search_ytmusic_albums,
)
from shared.downloader.youtube.ytdlp import Cookies
from shared.identification import (
    SAME_AUDIO,
    Agreement,
    Comparison,
    Scale,
    Observation,
    assign,
    compare_duration,
    compare_words,
    decide,
    folded_contains,
    level,
)
from shared.text_utils import match_tokens
from shared.url_utils import validate_youtube_video_id

logger = logging.getLogger(__name__)

# An upload is a release track when its running time agrees and so does
# something that names the music: running time alone fits other pieces.
TRACK = Scale(level("track", *({"duration", d} for d in ("work", "movement", "title"))))
# Movement by movement, an upload has to be this work and this movement.
MOVEMENT = Scale(level("movement", {"work", "movement"}))
# One movement found on its own can be a coincidence of running times; two
# that agree are the same recording.
_MIN_PARTIAL_PAIRS = 2


def _work_composer(work: dict[str, Any]) -> str:
    composer = work.get("composer") or {}
    return str(composer.get("short_name") or composer.get("name") or "")


def _upload_relations(
    uploads: list[dict[str, Any]],
    album_title: str,
    work: dict[str, Any],
    identifier: WorkIdentifier,
) -> list[tuple[Agreement, Optional[int]]]:
    """For each upload: is it the work, and which of its movements."""
    movements = work.get("movements") or []
    out: list[tuple[Agreement, Optional[int]]] = []
    for upload in uploads:
        observation = Observation(
            title=str(upload.get("title") or ""),
            album_title=album_title,
            duration=int(upload.get("duration") or 0) or None,
            uploader=str(upload.get("channel") or ""),
            source_id=str(upload.get("id") or ""),
        )
        relation, claims = identifier.relate(observation, work)
        movement = assign_movement(claims, movements) if movements else claims.movement_number
        out.append((relation, movement))
    return out


def match_release_to_ytmusic_album(
    release_tracks: list[dict[str, Any]],
    yt_album: dict[str, Any],
    *,
    work: dict[str, Any],
    identifier: WorkIdentifier,
) -> dict[str, Any]:
    """Pairs a release's tracks with the uploads of one YouTube Music album.

    The channel of an upload is never read: box sets on YouTube Music often
    carry another performer's channel on their tracks.
    """
    uploads = [t for t in (yt_album.get("tracks") or []) if isinstance(t, dict)]
    relations = _upload_relations(uploads, str(yt_album.get("title") or ""), work, identifier)

    def compare(r: int, c: int) -> dict[str, Agreement]:
        track, upload = release_tracks[r], uploads[c]
        relation, movement = relations[c]
        position = int(track.get("movement_position") or r + 1)
        dims = {
            "work": relation,
            "movement": Agreement.UNKNOWN if movement is None else (
                Agreement.AGREE if movement == position else Agreement.CONFLICT
            ),
            "duration": compare_duration(track.get("duration"), upload.get("duration"), SAME_AUDIO),
        }
        if compare_words(match_tokens(upload.get("title")), match_tokens(track.get("title"))) is Agreement.AGREE:
            dims["title"] = Agreement.AGREE
        return dims

    pairs = assign(len(release_tracks), len(uploads), compare, TRACK) if uploads else {}
    assignments = []
    for r, (c, verdict) in sorted(pairs.items()):
        track, upload = release_tracks[r], uploads[c]
        assignments.append({
            "movement_position": int(track.get("movement_position") or r + 1),
            "release_track_title": track.get("title"),
            "deezer_id": track.get("deezer_id"),
            "video_id": upload.get("id"),
            "yt_title": upload.get("title"),
            "duration_release": int(track.get("duration") or 0),
            "duration_yt": int(upload.get("duration") or 0),
            "agreed": sorted(verdict.agreed),
        })
    paired = {r for r in pairs}
    matched = bool(release_tracks) and len(paired) == len(release_tracks)
    partial = not matched and len(paired) >= min(_MIN_PARTIAL_PAIRS, len(release_tracks))
    return {
        "matched": matched,
        "partial": partial and bool(paired),
        "paired": len(paired),
        "coverage": round(len(paired) / len(release_tracks), 4) if release_tracks else 0.0,
        "reason": "matched_all_movements" if matched else ("partial_movement_match" if partial and paired else "no_pairs"),
        "album_id": yt_album.get("id"),
        "album_title": yt_album.get("title"),
        "assignments": sorted(assignments, key=lambda a: a["movement_position"]),
        "unmatched_positions": [
            int(t.get("movement_position") or idx + 1) for idx, t in enumerate(release_tracks) if idx not in paired
        ],
    }


def _warm_opening_movement(get_downloader: Optional[Callable[..., Any]], video_id: str) -> None:
    if not get_downloader or not validate_youtube_video_id(video_id):
        return
    try:
        if not preview_streams.is_warm(video_id):
            preview_cache.request_prefetch(
                [video_id],
                download=False,
                resolver=lambda vid: preview_streams.resolve(get_downloader, vid),
            )
    except Exception as exc:
        logger.debug("Classic preview warm skipped for %s: %s", video_id, exc)


def _downloader_handle(get_downloader: Optional[Callable[..., Any]]) -> tuple[Any, Cookies]:
    if get_downloader is None:
        return None, Cookies()
    dl = get_downloader(open_browser=False).downloader
    cookies = getattr(dl, "cookies", None)
    if not isinstance(cookies, Cookies):
        cookies = Cookies()
    return dl, cookies


def _build_q2_choices(
    work: dict[str, Any],
    recording: dict[str, Any],
    *,
    catalogue: Any,
    partial_match: Optional[dict[str, Any]] = None,
    tried_release_ids: Optional[set[str]] = None,
) -> list[dict[str, Any]]:
    """Build all six explicit Q2 fallback choices when an interpretation cannot play as one release."""
    tried = tried_release_ids or set()
    alt_releases = [
        {
            "id": rel["id"],
            "title": rel.get("title"),
            "label": rel.get("label"),
            "year": rel.get("year"),
            "completeness": rel.get("completeness"),
            "already_tried": rel["id"] in tried,
        }
        for rel in (recording.get("releases") or [])[1:]
    ]

    missing_movements: list[dict[str, Any]] = list(recording.get("missing_movements") or [])
    if partial_match and partial_match.get("unmatched_positions"):
        matched_map = {a["movement_position"]: a for a in partial_match.get("assignments") or []}
        by_pos = {
            int(m.get("position") or idx): m.get("title") or f"Movement {idx}"
            for idx, m in enumerate(work.get("movements") or [], start=1)
        }
        missing_movements = [
            {"position": pos, "title": by_pos.get(pos, f"Movement {pos}")}
            for pos in partial_match["unmatched_positions"]
        ]
        matched_kept = list(matched_map.values())
    else:
        matched_kept = []

    other_interps: list[dict[str, Any]] = []
    cached_interps = catalogue.get_cached_interpretations(work["id"], max_age_sec=7 * 86400.0)
    if cached_interps:
        others = [r for r in (cached_interps.get("recordings") or []) if r["id"] != recording["id"]]
        statuses = catalogue.get_recording_statuses([r["id"] for r in others])
        for other in others[:12]:
            other_interps.append({
                "recording_id": other["id"],
                "performers_summary": other.get("performers_summary"),
                "year": other.get("year"),
                "label": other.get("label"),
                "completeness": other.get("completeness"),
                "status": statuses.get(other["id"], {"status": "unknown"}).get("status", "unknown"),
            })

    return [
        {
            "id": "alternate_release",
            "number": 1,
            "available": bool(alt_releases),
            "releases": alt_releases,
        },
        {
            "id": "missing_movements_only",
            "number": 2,
            "available": bool(missing_movements) and bool(matched_kept),
            "missing_movements": missing_movements,
            "matched_count": len(matched_kept),
        },
        {
            "id": "other_interpretations",
            "number": 3,
            "available": bool(other_interps),
            "interpretations": other_interps,
        },
        {
            "id": "whole_work_video",
            "number": 4,
            "available": True,
            "warning": "Different source — may be a different performance.",
        },
        {
            "id": "movement_by_movement",
            "number": 5,
            "available": True,
            "warning": "Searching movement by movement may mix different performances.",
        },
        {
            "id": "unavailable",
            "number": 6,
            "available": True,
            "retry_after_sec": 300,
        },
    ]


def _album_queries(release: dict[str, Any], recording: dict[str, Any], work: dict[str, Any]) -> list[str]:
    """The release by its own title, then the work by its composer, each with the first performer."""
    performer = (recording.get("performers") or [{}])[0].get("name") or ""
    work_title = str(work.get("display_title") or work.get("title") or "")
    queries = [
        " ".join(p for p in (release.get("title") or "", performer) if p).strip(),
        " ".join(p for p in (_work_composer(work), work_title, performer) if p).strip(),
    ]
    return [q for i, q in enumerate(queries) if q and q not in queries[:i]]


def _resolve_single_release(
    release: dict[str, Any],
    recording: dict[str, Any],
    work: dict[str, Any],
    *,
    identifier: WorkIdentifier,
    cookies: Cookies,
) -> tuple[Optional[dict[str, Any]], list[dict[str, Any]], list[str]]:
    """The album that holds this release: the first one every track pairs with, else the best partial."""
    sources: list[str] = []
    evaluated: list[dict[str, Any]] = []
    seen: set[str] = set()
    for query in _album_queries(release, recording, work):
        sources.append(f"ytmusic:search:{query}")
        try:
            album_cands = search_ytmusic_albums(query, cookies=cookies, max_results=4)
        except Exception as exc:
            logger.info("YouTube Music album search failed for %r: %s", query, exc)
            evaluated.append({"query": query, "error": str(exc), "matched": False, "partial": False, "paired": 0})
            continue
        for cand in album_cands:
            bid = str(cand.get("id") or "")
            if not bid or bid in seen:
                continue
            seen.add(bid)
            sources.append(f"ytmusic:album:{bid}")
            try:
                yt_album = extract_ytmusic_album(bid, cookies=cookies)
            except Exception as exc:
                evaluated.append({"album_id": bid, "error": str(exc), "matched": False, "partial": False, "paired": 0})
                continue
            match = match_release_to_ytmusic_album(
                release.get("tracks") or [], yt_album, work=work, identifier=identifier,
            )
            evaluated.append(match)
            if match["matched"]:
                return match, evaluated, sources
    partials = [m for m in evaluated if m.get("partial")]
    if partials:
        return max(partials, key=lambda m: m["paired"]), evaluated, sources
    return None, evaluated, sources


def _movements_from_match(
    work: dict[str, Any],
    release: dict[str, Any],
    match: dict[str, Any],
    *,
    source_kind: str,
) -> list[dict[str, Any]]:
    by_pos = {int(a["movement_position"]): a for a in match.get("assignments") or []}
    rel_by_pos = {int(t["movement_position"]): t for t in release.get("tracks") or [] if t.get("movement_position")}
    out: list[dict[str, Any]] = []
    for idx, mvt in enumerate(work.get("movements") or [], start=1):
        pos = int(mvt.get("position") or idx)
        assigned = by_pos.get(pos)
        rel_tr = rel_by_pos.get(pos)
        out.append({
            "position": pos,
            "title": mvt.get("title") or f"Movement {pos}",
            "attacca_next": bool(mvt.get("attacca_next")),
            "duration": (assigned or {}).get("duration_yt") or (rel_tr or {}).get("duration") or 0,
            "video_id": (assigned or {}).get("video_id"),
            "verified": bool(assigned and assigned.get("video_id")),
            "source_kind": source_kind if assigned else "missing",
            "deezer_id": (rel_tr or {}).get("deezer_id"),
            "isrc": (rel_tr or {}).get("isrc"),
        })
    return out


def resolve_recording(
    work: dict[str, Any],
    recording: dict[str, Any],
    *,
    catalogue: Any,
    get_downloader: Optional[Callable[..., Any]] = None,
    force: bool = False,
    release_id: Optional[str] = None,
) -> dict[str, Any]:
    """Resolve one Classic recording as a single unit via YouTube Music album matching."""
    rec_id = recording["id"]
    local_movements = [m for m in (recording.get("movements") or []) if m.get("track_id")]
    if recording.get("source") == "local" or (local_movements and len(local_movements) == len(recording.get("movements") or [])):
        work_mvts = {int(m.get("position") or i): m for i, m in enumerate(work.get("movements") or [], start=1)}
        merged_mvts = [
            {
                **m,
                "attacca_next": bool(work_mvts.get(int(m.get("position") or idx), {}).get("attacca_next")),
                "verified": True,
                "source_kind": "local_library",
            }
            for idx, m in enumerate(local_movements, start=1)
        ]
        return {
            "recording_id": rec_id,
            "work_id": work["id"],
            "status": "playable",
            "source_kind": "local_library",
            "matched_release": {"id": rec_id, "title": recording.get("label") or "Local Library"},
            "movements": merged_mvts,
            "choices": [],
            "trace_id": None,
        }
    if not force:
        cached = catalogue.get_release_resolution(rec_id, release_id=release_id)
        if cached is not None:
            return {**cached, "cached": True}

    _, cookies = _downloader_handle(get_downloader)
    releases = list(recording.get("releases") or [])
    if not releases and recording.get("primary_release"):
        releases = [recording["primary_release"]]

    if release_id:
        releases = [r for r in releases if r.get("id") == release_id] + [r for r in releases if r.get("id") != release_id]

    sources_tried: list[str] = []
    all_candidates: list[dict[str, Any]] = []
    tried_ids: set[str] = set()
    best_partial: Optional[dict[str, Any]] = None
    best_partial_release: Optional[dict[str, Any]] = None

    identifier = WorkIdentifier(catalogue)
    # Primary release + Q2 Choice 1 (automatic alternate releases of the same recording).
    for idx, rel in enumerate(releases[:4]):
        tried_ids.add(str(rel.get("id") or ""))
        top, evals, srcs = _resolve_single_release(rel, recording, work, identifier=identifier, cookies=cookies)
        sources_tried.extend(srcs)
        all_candidates.extend(evals)
        if top and top.get("matched") and rel.get("completeness") == "complete":
            source_kind = "release_album" if idx == 0 else "alternate_release"
            movements = _movements_from_match(work, rel, top, source_kind=source_kind)
            opening_vid = next((m["video_id"] for m in movements if m.get("video_id")), "")
            if opening_vid:
                _warm_opening_movement(get_downloader, opening_vid)
            payload = {
                "recording_id": rec_id,
                "work_id": work["id"],
                "status": "playable",
                "source_kind": source_kind,
                "automatic_alternate": idx > 0,
                "matched_release": rel,
                "yt_album": {"id": top.get("album_id"), "title": top.get("album_title")},
                "match_version": AUDIO_MATCH_VERSION,
                "movements": movements,
                "choices": [],
                "reason": top.get("reason"),
            }
            trace = record_trace(
                kind="release_album_match",
                work_id=work["id"],
                recording_id=rec_id,
                sources_tried=sources_tried,
                candidates=all_candidates,
                outcome="playable",
                reason=f"Resolved via {source_kind} ({rel.get('title')})",
                extra={"release_id": rel.get("id"), "yt_album_id": top.get("album_id")},
                catalogue=catalogue,
            )
            payload["trace_id"] = trace["trace_id"]
            catalogue.set_release_resolution(
                recording_id=rec_id,
                work_id=work["id"],
                status="playable",
                payload=payload,
                release_id=release_id,
            )
            return payload
        if top and (top.get("matched") or top.get("partial")):
            if best_partial is None or top["paired"] > best_partial["paired"]:
                best_partial = top
                best_partial_release = rel

    status = "partial" if best_partial is not None else "unresolved"
    partial_movements = (
        _movements_from_match(work, best_partial_release, best_partial, source_kind="partial_release")
        if best_partial and best_partial_release
        else []
    )
    choices = _build_q2_choices(
        work,
        recording,
        catalogue=catalogue,
        partial_match=best_partial,
        tried_release_ids=tried_ids,
    )
    reason = (best_partial or {}).get("reason") or "no_matching_ytmusic_album"
    # Nothing was looked at because YouTube Music did not answer: say so, and
    # do not keep it, so the next attempt searches again.
    unreachable = bool(all_candidates) and all("error" in c for c in all_candidates)
    if unreachable:
        reason = "search_failed"
    trace = record_trace(
        kind="release_album_match",
        work_id=work["id"],
        recording_id=rec_id,
        sources_tried=sources_tried,
        candidates=all_candidates,
        outcome=status,
        reason=reason,
        choices_offered=choices,
        catalogue=catalogue,
    )
    payload = {
        "recording_id": rec_id,
        "work_id": work["id"],
        "status": status,
        "source_kind": "abstained",
        "matched_release": best_partial_release,
        "movements": partial_movements,
        "choices": choices,
        "reason": reason,
        "trace_id": trace["trace_id"],
        "match_version": AUDIO_MATCH_VERSION,
    }
    if not unreachable:
        catalogue.set_release_resolution(
            recording_id=rec_id,
            work_id=work["id"],
            status=status,
            payload=payload,
            release_id=release_id,
        )
    return payload


def apply_q2_choice(
    work: dict[str, Any],
    recording: dict[str, Any],
    *,
    choice: str,
    payload: Optional[dict[str, Any]] = None,
    catalogue: Any,
    get_downloader: Optional[Callable[..., Any]] = None,
) -> dict[str, Any]:
    """Execute an explicit listener Q2 choice and trace what happened."""
    opts = payload or {}
    rec_id = recording["id"]
    work_id = work["id"]
    _, cookies = _downloader_handle(get_downloader)

    if choice == "other_interpretations":
        target_id = str(opts.get("target_recording_id") or "").strip()
        if not target_id:
            raise ValueError("target_recording_id is required for other_interpretations")
        found = catalogue.find_cached_recording(target_id)
        if not found:
            raise ValueError("Target interpretation not found")
        _, target_rec = found
        res = resolve_recording(work, target_rec, catalogue=catalogue, get_downloader=get_downloader)
        record_trace(
            kind="q2_choice_taken",
            work_id=work_id,
            recording_id=rec_id,
            outcome=res["status"],
            reason=f"Switched to interpretation {target_id}",
            choice_taken={"choice": choice, "target_recording_id": target_id},
            catalogue=catalogue,
        )
        return res

    if choice == "alternate_release":
        rid = str(opts.get("release_id") or "").strip()
        if not rid:
            raise ValueError("release_id is required for alternate_release")
        res = resolve_recording(work, recording, catalogue=catalogue, get_downloader=get_downloader, force=True, release_id=rid)
        record_trace(
            kind="q2_choice_taken",
            work_id=work_id,
            recording_id=rec_id,
            outcome=res["status"],
            reason=f"Explicit alternate_release {rid}",
            choice_taken={"choice": choice, "release_id": rid},
            catalogue=catalogue,
        )
        return res

    if choice == "whole_work_video":
        chosen_vid = str(opts.get("video_id") or "").strip()
        if not chosen_vid:
            comp_name = ((work.get("composer") or {}).get("short_name") or (work.get("composer") or {}).get("name") or "")
            perf_name = (recording.get("performers") or [{}])[0].get("name") or ""
            query = f"{comp_name} {work.get('display_title') or work.get('title')} {perf_name}".strip()
            expected_total = sum(int(t.get("duration") or 0) for t in ((recording.get("primary_release") or {}).get("tracks") or []))
            raw_videos = search_whole_work_videos(query, cookies, max_results=8)
            candidates = []
            for row in raw_videos:
                dur = int(row.get("duration") or 0)
                dur_diff = abs(dur - expected_total) / max(expected_total, 1) if expected_total > 0 and dur > 0 else None
                candidates.append({
                    "video_id": row["id"],
                    "title": row.get("title"),
                    "channel": row.get("channel"),
                    "duration": dur,
                    "expected_duration": expected_total,
                    "duration_delta": round(dur_diff, 3) if dur_diff is not None else None,
                    "thumbnail": row.get("thumbnail"),
                })
            trace = record_trace(
                kind="q2_choice_taken",
                work_id=work_id,
                recording_id=rec_id,
                sources_tried=[f"youtube:whole_work:{query}"],
                candidates=candidates,
                outcome="candidates_ready" if candidates else "empty",
                reason="Whole-work YouTube candidates presented to listener",
                choice_taken={"choice": choice, "step": "search"},
                catalogue=catalogue,
            )
            return {
                "recording_id": rec_id,
                "work_id": work_id,
                "status": "needs_selection",
                "source_kind": "whole_work_video",
                "source_warning": "Different source — may be a different performance.",
                "candidates": candidates,
                "trace_id": trace["trace_id"],
            }

        if not validate_youtube_video_id(chosen_vid):
            raise ValueError("Invalid YouTube video_id")
        _warm_opening_movement(get_downloader, chosen_vid)
        movements = [{
            "position": 1,
            "title": str(opts.get("title") or work.get("display_title") or work.get("title")),
            "attacca_next": False,
            "duration": int(opts.get("duration") or 0),
            "video_id": chosen_vid,
            "verified": False,
            "source_kind": "whole_work_video",
        }]
        trace = record_trace(
            kind="q2_choice_taken",
            work_id=work_id,
            recording_id=rec_id,
            outcome="playable",
            reason=f"Listener chose whole-work video {chosen_vid}",
            choice_taken={"choice": choice, "video_id": chosen_vid},
            catalogue=catalogue,
        )
        result = {
            "recording_id": rec_id,
            "work_id": work_id,
            "status": "playable",
            "source_kind": "whole_work_video",
            "source_warning": "Different source — may be a different performance.",
            "movements": movements,
            "trace_id": trace["trace_id"],
        }
        catalogue.set_release_resolution(
            recording_id=rec_id,
            work_id=work_id,
            status="playable",
            payload=result,
        )
        return result

    if choice in ("movement_by_movement", "missing_movements_only"):
        existing = catalogue.get_release_resolution(rec_id) if choice == "missing_movements_only" else None
        existing_by_pos = {
            int(m["position"]): m
            for m in ((existing or {}).get("movements") or [])
            if m.get("video_id")
        }
        comp_name = _work_composer(work)
        perf_name = (recording.get("performers") or [{}])[0].get("name") or ""
        performer_tokens = [match_tokens(p.get("name")) for p in recording.get("performers") or [] if p.get("name")]
        movements: list[dict[str, Any]] = []
        sources_tried: list[str] = []
        candidates_trace: list[dict[str, Any]] = []
        identifier = WorkIdentifier(catalogue)

        for idx, mvt in enumerate(work.get("movements") or [], start=1):
            pos = int(mvt.get("position") or idx)
            if choice == "missing_movements_only" and pos in existing_by_pos:
                movements.append(existing_by_pos[pos])
                continue
            mvt_title = str(mvt.get("title") or f"Movement {pos}")
            artist_q = f"{comp_name} {perf_name}".strip() or comp_name or perf_name
            title_q = f"{work.get('title')}: {mvt_title}"
            sources_tried.append(f"youtube:per_movement:{pos}:{title_q}")
            try:
                rows = search_match_candidates(artist_q, title_q, cookies, max_results=6)
            except Exception:
                rows = []
            rows = [r for r in rows if validate_youtube_video_id(str(r.get("id") or ""))]
            relations = _upload_relations(rows, "", work, identifier)
            comparisons = []
            for row, (relation, movement) in zip(rows, relations):
                words = (*match_tokens(row.get("title")), *match_tokens(row.get("channel")))
                comparisons.append(Comparison(str(row["id"]), {
                    "work": relation,
                    "movement": Agreement.UNKNOWN if movement is None else (
                        Agreement.AGREE if movement == pos else Agreement.CONFLICT
                    ),
                    # Performances differ in running time, so only the performer can prefer one.
                    "performer": Agreement.AGREE if any(folded_contains(words, t) for t in performer_tokens if t) else Agreement.UNKNOWN,
                }))
            verdict = decide(
                comparisons,
                MOVEMENT,
                # Several uploads of this movement that state the same things are as good as each other.
                same_entity=lambda a, b: a.agreed == b.agreed,
                representative=lambda c: [str(r["id"]) for r in rows].index(c.candidate_id),
            )
            best = next((r for r in rows if str(r["id"]) == verdict.entity_id), None)
            candidates_trace.append({
                "movement_position": pos,
                "video_id": verdict.entity_id,
                "status": verdict.status,
                "agreed": sorted(verdict.agreed),
            })
            movements.append({
                "position": pos,
                "title": mvt_title,
                "attacca_next": bool(mvt.get("attacca_next")),
                "duration": int((best or {}).get("duration") or 0),
                "video_id": verdict.entity_id,
                "verified": best is not None,
                "source_kind": "mixed_per_movement" if best else "missing",
            })

        playable_any = any(m.get("video_id") for m in movements)
        opening_vid = next((m["video_id"] for m in movements if m.get("video_id")), "")
        if opening_vid:
            _warm_opening_movement(get_downloader, opening_vid)
        trace = record_trace(
            kind="q2_choice_taken",
            work_id=work_id,
            recording_id=rec_id,
            sources_tried=sources_tried,
            candidates=candidates_trace,
            outcome="playable" if playable_any else "unavailable",
            reason=f"Listener selected {choice}",
            choice_taken={"choice": choice},
            catalogue=catalogue,
        )
        result = {
            "recording_id": rec_id,
            "work_id": work_id,
            "status": "playable" if playable_any else "unavailable",
            "source_kind": "mixed_per_movement",
            "mixed_performance_warning": True,
            "source_warning": "Movement-by-movement resolution — may mix different performances.",
            "movements": movements,
            "trace_id": trace["trace_id"],
        }
        catalogue.set_release_resolution(
            recording_id=rec_id,
            work_id=work_id,
            status=result["status"],
            payload=result,
        )
        return result

    if choice == "unavailable":
        trace = record_trace(
            kind="q2_choice_taken",
            work_id=work_id,
            recording_id=rec_id,
            outcome="unavailable",
            reason="Marked unavailable by listener / retry later",
            choice_taken={"choice": choice},
            catalogue=catalogue,
        )
        result = {
            "recording_id": rec_id,
            "work_id": work_id,
            "status": "unavailable",
            "source_kind": "unavailable",
            "retry_after_sec": 300,
            "movements": [],
            "choices": _build_q2_choices(work, recording, catalogue=catalogue),
            "trace_id": trace["trace_id"],
        }
        catalogue.set_release_resolution(
            recording_id=rec_id,
            work_id=work_id,
            status="unavailable",
            payload=result,
        )
        return result

    raise ValueError(f"Unsupported resolution choice: {choice}")
