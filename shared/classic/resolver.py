"""Whole-release YouTube Music album matching, Hungarian assignment, and Q2 choices (C8, C19)."""

from __future__ import annotations

import logging
import math
from typing import Any, Callable, Optional

from shared import preview_cache, preview_streams
from shared.classic.traces import record_trace
from shared.downloader.youtube.search import (
    extract_ytmusic_album,
    search_match_candidates,
    search_whole_work_videos,
    search_ytmusic_albums,
)
from shared.downloader.youtube.ytdlp import Cookies
from shared.resolution_confidence import best_candidate
from shared.text_utils import match_tokens
from shared.url_utils import validate_youtube_video_id

logger = logging.getLogger(__name__)

_BIG_COST = 1e6
_MIN_TRACK_SIMILARITY = 0.28
_MIN_ALBUM_CONFIDENCE = 0.62
_AMBIGUITY_MARGIN = 0.05


def optimal_track_assignment(cost_matrix: list[list[float]]) -> list[tuple[int, int]]:
    """Solve rectangular min-cost assignment using the Hungarian (Kuhn-Munkres) algorithm.

    Rows are release tracks (`m`), columns are candidate album tracks (`n`).
    Returns `(row_idx, col_idx)` pairs for assigned matches.
    """
    m = len(cost_matrix)
    if m == 0:
        return []
    n = len(cost_matrix[0])
    if n == 0:
        return []

    transposed = False
    if m > n:
        transposed = True
        matrix = [[cost_matrix[r][c] for r in range(m)] for c in range(n)]
        rows, cols = n, m
    else:
        matrix = [list(row) for row in cost_matrix]
        rows, cols = m, n

    u = [0.0] * (rows + 1)
    v = [0.0] * (cols + 1)
    p = [0] * (cols + 1)
    way = [0] * (cols + 1)

    for i in range(1, rows + 1):
        p[0] = i
        j0 = 0
        minv = [math.inf] * (cols + 1)
        used = [False] * (cols + 1)
        while True:
            used[j0] = True
            i0 = p[j0]
            delta = math.inf
            j1 = 0
            for j in range(1, cols + 1):
                if not used[j]:
                    cur = matrix[i0 - 1][j - 1] - u[i0] - v[j]
                    if cur < minv[j]:
                        minv[j] = cur
                        way[j] = j0
                    if minv[j] < delta:
                        delta = minv[j]
                        j1 = j
            for j in range(cols + 1):
                if used[j]:
                    u[p[j]] += delta
                    v[j] -= delta
                else:
                    minv[j] -= delta
            j0 = j1
            if p[j0] == 0:
                break
        while True:
            j1 = way[j0]
            p[j0] = p[j1]
            j0 = j1
            if j0 == 0:
                break

    pairs: list[tuple[int, int]] = []
    for j in range(1, cols + 1):
        if p[j] > 0:
            r_idx = p[j] - 1
            c_idx = j - 1
            if transposed:
                pairs.append((c_idx, r_idx))
            else:
                pairs.append((r_idx, c_idx))
    pairs.sort()
    return pairs


def _track_match_score(release_track: dict[str, Any], yt_track: dict[str, Any]) -> tuple[float, float]:
    """Score one release track against one YouTube Music track WITHOUT reading channel/artist."""
    dur_r = int(release_track.get("duration") or 0)
    dur_y = int(yt_track.get("duration") or 0)
    if dur_r > 0 and dur_y > 0:
        rel_diff = abs(dur_r - dur_y) / max(dur_r, dur_y)
        abs_diff = abs(dur_r - dur_y)
        # Hard duration rejection outside 6% and > 10s
        if rel_diff > 0.06 and abs_diff > 10:
            return 0.0, rel_diff
        if rel_diff <= 0.025 or abs_diff <= 4:
            dur_score = 1.0 - min(rel_diff * 4.0, 0.25)
        else:
            dur_score = 0.65 - min(rel_diff * 4.0, 0.35)
    else:
        rel_diff = 0.0
        dur_score = 0.40 if dur_r == dur_y == 0 else 0.25

    t_r = set(match_tokens(release_track.get("title") or ""))
    t_y = set(match_tokens(yt_track.get("title") or ""))
    if t_r and t_y:
        union = len(t_r | t_y)
        jaccard = len(t_r & t_y) / union if union else 0.0
        recall = len(t_r & t_y) / len(t_r)
        title_score = max(jaccard, 0.7 * recall)
    else:
        title_score = 0.0

    # Weighted combined confidence; requires non-trivial combined score.
    combined = 0.60 * dur_score + 0.40 * title_score
    return round(combined, 4), round(rel_diff, 4)


def match_release_to_ytmusic_album(
    release_tracks: list[dict[str, Any]],
    yt_album: dict[str, Any],
    *,
    release_title: str = "",
) -> dict[str, Any]:
    """Order-independent release-to-YouTube-Music album matching.

    Deliberately ignores ``yt_track["channel"]`` because YouTube box sets
    frequently mislabel track channels (e.g. Karajan on a Kleiber box).
    """
    yt_tracks = yt_album.get("tracks") if isinstance(yt_album.get("tracks"), list) else []
    if not release_tracks or not yt_tracks:
        return {
            "matched": False,
            "confidence": 0.0,
            "reason": "empty_tracks",
            "assignments": [],
            "unmatched_positions": [t.get("movement_position") for t in release_tracks],
        }

    cost_matrix: list[list[float]] = []
    score_matrix: list[list[float]] = []
    delta_matrix: list[list[float]] = []
    for r_tr in release_tracks:
        cost_row: list[float] = []
        score_row: list[float] = []
        delta_row: list[float] = []
        for y_tr in yt_tracks:
            sc, delta = _track_match_score(r_tr, y_tr)
            score_row.append(sc)
            delta_row.append(delta)
            cost_row.append(1.0 - sc if sc >= _MIN_TRACK_SIMILARITY else _BIG_COST)
        cost_matrix.append(cost_row)
        score_matrix.append(score_row)
        delta_matrix.append(delta_row)

    raw_pairs = optimal_track_assignment(cost_matrix)
    assignments: list[dict[str, Any]] = []
    assigned_rows: set[int] = set()
    for r_idx, y_idx in raw_pairs:
        sc = score_matrix[r_idx][y_idx]
        if cost_matrix[r_idx][y_idx] >= _BIG_COST or sc < _MIN_TRACK_SIMILARITY:
            continue
        r_tr = release_tracks[r_idx]
        y_tr = yt_tracks[y_idx]
        assignments.append({
            "movement_position": int(r_tr.get("movement_position") or (r_idx + 1)),
            "release_track_title": r_tr.get("title"),
            "deezer_id": r_tr.get("deezer_id"),
            "video_id": y_tr.get("id"),
            "yt_title": y_tr.get("title"),
            "duration_release": int(r_tr.get("duration") or 0),
            "duration_yt": int(y_tr.get("duration") or 0),
            "relative_delta": delta_matrix[r_idx][y_idx],
            "score": sc,
        })
        assigned_rows.add(r_idx)

    coverage = len(assignments) / len(release_tracks)
    mean_pair_score = (sum(a["score"] for a in assignments) / len(assignments)) if assignments else 0.0
    max_delta = max((a["relative_delta"] for a in assignments), default=1.0)

    title_r = set(match_tokens(release_title))
    title_y = set(match_tokens(yt_album.get("title") or ""))
    album_title_overlap = (len(title_r & title_y) / len(title_r)) if title_r and title_y else 0.5

    confidence = round(0.55 * coverage + 0.35 * mean_pair_score + 0.10 * album_title_overlap, 4)
    matched = coverage == 1.0 and confidence >= _MIN_ALBUM_CONFIDENCE
    partial = not matched and len(assignments) > 0 and confidence >= 0.35

    reason = (
        "matched_all_movements"
        if matched
        else ("partial_movement_match" if partial else "insufficient_evidence")
    )
    unmatched_positions = [
        int(release_tracks[idx].get("movement_position") or (idx + 1))
        for idx in range(len(release_tracks))
        if idx not in assigned_rows
    ]
    return {
        "matched": matched,
        "partial": partial,
        "confidence": confidence,
        "coverage": round(coverage, 4),
        "max_relative_delta": round(max_delta, 4),
        "reason": reason,
        "album_id": yt_album.get("id"),
        "album_title": yt_album.get("title"),
        "assignments": sorted(assignments, key=lambda a: a["movement_position"]),
        "unmatched_positions": unmatched_positions,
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


def _resolve_single_release(
    release: dict[str, Any],
    recording: dict[str, Any],
    *,
    cookies: Cookies,
) -> tuple[Optional[dict[str, Any]], list[dict[str, Any]], list[str]]:
    perf_hint = (recording.get("performers") or [{}])[0].get("name") or ""
    query = f"{release.get('title') or ''} {perf_hint}".strip()
    sources: list[str] = [f"ytmusic:search:{query}"]
    try:
        album_cands = search_ytmusic_albums(query, cookies=cookies, max_results=4)
    except Exception as exc:
        logger.info("YouTube Music album search failed for %r: %s", query, exc)
        return None, [], sources

    evaluated: list[dict[str, Any]] = []
    for cand in album_cands:
        bid = str(cand.get("id") or "")
        if not bid:
            continue
        sources.append(f"ytmusic:album:{bid}")
        try:
            yt_album = extract_ytmusic_album(bid, cookies=cookies)
        except Exception as exc:
            evaluated.append({"album_id": bid, "error": str(exc), "confidence": 0.0, "matched": False})
            continue
        match = match_release_to_ytmusic_album(
            release.get("tracks") or [],
            yt_album,
            release_title=release.get("title") or "",
        )
        evaluated.append(match)

    evaluated.sort(key=lambda m: (-int(bool(m.get("matched"))), -float(m.get("confidence") or 0.0)))
    if not evaluated:
        return None, evaluated, sources

    top = evaluated[0]
    if top.get("matched") and len(evaluated) > 1:
        second = evaluated[1]
        if (
            second.get("matched")
            and second.get("album_id") != top.get("album_id")
            and abs(float(top["confidence"]) - float(second["confidence"])) < _AMBIGUITY_MARGIN
            and float(top["confidence"]) < 0.90
        ):
            top = {**top, "matched": False, "abstained": True, "reason": "ambiguous_top_albums"}
            evaluated[0] = top
    return top, evaluated, sources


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

    # Primary release + Q2 Choice 1 (automatic alternate releases of the same recording).
    for idx, rel in enumerate(releases[:4]):
        tried_ids.add(str(rel.get("id") or ""))
        top, evals, srcs = _resolve_single_release(rel, recording, cookies=cookies)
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
                "yt_album": {"id": top.get("album_id"), "title": top.get("album_title"), "confidence": top.get("confidence")},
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
            if best_partial is None or float(top.get("confidence") or 0) > float(best_partial.get("confidence") or 0):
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
    }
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
        comp_name = ((work.get("composer") or {}).get("short_name") or (work.get("composer") or {}).get("name") or "")
        perf_name = (recording.get("performers") or [{}])[0].get("name") or ""
        rel_tracks = {
            int(t["movement_position"]): t
            for t in ((recording.get("primary_release") or {}).get("tracks") or [])
            if t.get("movement_position")
        }
        movements: list[dict[str, Any]] = []
        sources_tried: list[str] = []
        candidates_trace: list[dict[str, Any]] = []

        for idx, mvt in enumerate(work.get("movements") or [], start=1):
            pos = int(mvt.get("position") or idx)
            if choice == "missing_movements_only" and pos in existing_by_pos:
                movements.append(existing_by_pos[pos])
                continue
            rel_tr = rel_tracks.get(pos)
            dur = int((rel_tr or {}).get("duration") or 0) or None
            mvt_title = str(mvt.get("title") or f"Movement {pos}")
            artist_q = f"{comp_name} {perf_name}".strip() or comp_name or perf_name
            title_q = f"{work.get('title')}: {mvt_title}"
            sources_tried.append(f"youtube:per_movement:{pos}:{title_q}")
            try:
                rows = search_match_candidates(artist_q, title_q, cookies, max_results=6)
            except Exception:
                rows = []
            best, score, reason, _ = best_candidate(artist_q, title_q, dur, rows)
            vid = str((best or {}).get("id") or "")
            verified = bool(
                validate_youtube_video_id(vid)
                and reason in {"title_artist_duration", "title_artist"}
                and float(score or 0) >= 0.72
            )
            candidates_trace.append({
                "movement_position": pos,
                "video_id": vid or None,
                "score": round(float(score or 0), 3),
                "reason": reason,
                "verified": verified,
            })
            movements.append({
                "position": pos,
                "title": mvt_title,
                "attacca_next": bool(mvt.get("attacca_next")),
                "duration": int((best or {}).get("duration") or dur or 0),
                "video_id": vid if validate_youtube_video_id(vid) else None,
                "verified": verified,
                "source_kind": "mixed_per_movement",
                "confidence": round(float(score or 0), 3),
                "confidence_reason": reason,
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
