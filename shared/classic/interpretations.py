"""Interpretations discovery, performer role extraction, reissue merging, and excerpt flags (C7)."""

from __future__ import annotations

import hashlib
import logging
import re
from concurrent.futures import ThreadPoolExecutor, as_completed
from typing import Any, Optional

from shared.classic import parser
from shared.classic.identification import IDENTIFICATION_VERSION, WorkIdentifier, assign_movement
from shared.classic.traces import record_trace
from shared.classic import openopus
from shared.identification import observation_from_deezer
from shared.providers import deezer
from shared.text_utils import collapse_text, fold_text, match_tokens

logger = logging.getLogger(__name__)

_ORCHESTRA_HINTS = (
    "orchestra", "orchestre", "orquesta", "philharmonic", "philharmoniker",
    "philharmonia", "symphoniker", "staatskapelle", "gewandhaus",
    "concertgebouw", "sinfonietta", "akademie", "academy of", "kammerorchester",
    "chamber orchestra", "symphony",
)
_CHOIR_HINTS = (
    "choir", "chorus", "coro", "choeur", "chor", "singers", "schola",
    "vox", "cantori", "voces", "chapelle", "monteverdi choir",
)
_ENSEMBLE_HINTS = (
    "ensemble", "quartet", "quartett", "quatuor", "cuarteto", "quintet",
    "trio", "consort", "collegium", "solisti", "baroque", "players",
    "les arts florissants", "il giardino", "musiciens",
)
_CONDUCTOR_HINTS = (
    "kleiber", "karajan", "bernstein", "abbado", "rattle", "harnoncourt",
    "gardiner", "savall", "herreweghe", "nagano", "dudamel", "muti",
    "haitink", "solti", "klemperer", "furtwangler", "toscanini", "bohm",
    "bostock", "celibidache", "currentzis", "makela", "jansons",
    "chailly", "bologna", "noseda", "pappano", "suzuki", "koopman",
    "bruggen", "pinnock", "hogwood", "christie", "alessandrini",
    "luks", "jacobs", "minkowski", "bylsma", "ozawa", "mehta",
    "szell", "reiner", "ormandy", "boulez", "salonen", "barto",
    "levine", "davis", "previn", "barenboim", "blomstedt", "thielemann",
)


def _performer_id(name: str) -> str:
    slug = re.sub(r"[^a-z0-9]+", "-", fold_text(name)).strip("-")
    if not slug:
        slug = hashlib.sha1(name.encode("utf-8"), usedforsecurity=False).hexdigest()[:12]
    return f"perf:{slug[:64]}"


def _is_composer_name(name: str, composer: dict[str, Any]) -> bool:
    cand = fold_text(name)
    if not cand:
        return True
    comp_names = [
        fold_text(composer.get("name")),
        fold_text(composer.get("short_name")),
        *(fold_text(a) for a in (composer.get("aliases") or [])),
    ]
    cand_tokens = set(match_tokens(cand))
    for cn in comp_names:
        if not cn:
            continue
        if cand == cn:
            return True
        cn_tokens = match_tokens(cn)
        if cn_tokens and cn_tokens[-1] in cand_tokens and len(cand_tokens & set(cn_tokens)) >= min(2, len(cn_tokens)):
            return True
    return False


def _classify_performer_role(
    name: str,
    *,
    has_ensemble_present: bool,
    work_genre: str,
    openopus_roles: dict[str, str],
) -> str:
    folded = fold_text(name)
    if name in openopus_roles:
        oo = openopus_roles[name].lower()
        if "conduct" in oo:
            return "conductor"
        if "orchestra" in oo:
            return "orchestra"
        if "choir" in oo or "chorus" in oo:
            return "choir"
        if "ensemble" in oo:
            return "ensemble"
        if oo:
            return "soloist"
    if any(hint in folded for hint in _CHOIR_HINTS):
        return "choir"
    if any(hint in folded for hint in _ORCHESTRA_HINTS):
        return "orchestra"
    if any(hint in folded for hint in _ENSEMBLE_HINTS):
        return "ensemble"
    if any(hint in folded for hint in _CONDUCTOR_HINTS):
        return "conductor"
    # On orchestral/choral/opera recordings where an orchestra/choir is already named,
    # an additional uninstrumented person on an orchestral symphony/mass is typically the conductor.
    if has_ensemble_present and work_genre in ("symphony", "mass", "opera", "orchestral", "contemporary", "stage", "vocal"):
        return "conductor"
    return "soloist"


def extract_performers(
    album_data: dict[str, Any],
    sample_tracks: list[dict[str, Any]],
    composer: dict[str, Any],
    work: dict[str, Any],
    *,
    openopus_roles: Optional[dict[str, str]] = None,
    historical_composers: frozenset[str] = frozenset(),
) -> list[dict[str, Any]]:
    """Derive structured performer objects with roles from Deezer album & track credits.

    ``historical_composers`` holds folded names of composers who died before
    recording existed. Deezer credits every composer of a coupling or a
    compilation as a main artist, and none of them can be a performer.
    """
    raw_names: list[str] = []
    seen_folded: set[str] = set()

    def add_name(val: Any) -> None:
        clean = collapse_text(val)
        if not clean:
            return
        folded = fold_text(clean)
        if not folded or folded in seen_folded or _is_composer_name(clean, composer):
            return
        if folded in historical_composers:
            return
        if folded in {"various artists", "unknown artist", "classical"}:
            return
        seen_folded.add(folded)
        raw_names.append(clean)

    for contrib in album_data.get("contributors") or []:
        if isinstance(contrib, dict):
            add_name(contrib.get("name"))
    album_artist = album_data.get("artist")
    if isinstance(album_artist, dict):
        add_name(album_artist.get("name"))
    for tr in sample_tracks:
        art = tr.get("artist")
        if isinstance(art, dict):
            add_name(art.get("name"))
        elif isinstance(art, str):
            add_name(art)

    if not raw_names:
        return []

    roles_lookup = openopus_roles or {}
    has_ensemble = any(
        any(hint in fold_text(n) for hint in (*_ORCHESTRA_HINTS, *_ENSEMBLE_HINTS, *_CHOIR_HINTS))
        for n in raw_names
    )
    # Role rules depend on the form (concerto soloist vs symphony conductor), not on the broad genre.
    forms = parser.extract_forms(work.get("title") or "")
    genre = str(work.get("form") or (forms[0] if forms else "") or work.get("genre") or "classical").lower()
    out: list[dict[str, Any]] = []
    for name in raw_names:
        role = _classify_performer_role(
            name,
            has_ensemble_present=has_ensemble,
            work_genre=genre,
            openopus_roles=roles_lookup,
        )
        out.append({
            "id": _performer_id(name),
            "name": name,
            "role": role,
        })
    role_order = {"conductor": 0, "soloist": 1, "orchestra": 2, "ensemble": 3, "choir": 4, "performer": 5}
    out.sort(key=lambda item: (role_order.get(item["role"], 9), item["name"]))
    return out


def _year_from_date(value: Any) -> Optional[int]:
    m = re.match(r"(\d{4})", str(value or "").strip())
    return int(m.group(1)) if m else None


def _build_release_candidate(
    album_data: dict[str, Any],
    album_tracks: list[dict[str, Any]],
    work: dict[str, Any],
    composer: dict[str, Any],
    *,
    identifier: WorkIdentifier,
    openopus_roles: Optional[dict[str, str]] = None,
    historical_composers: frozenset[str] = frozenset(),
) -> Optional[dict[str, Any]]:
    movements = work.get("movements") or []
    total_movements = max(len(movements), 1)

    matched_tracks: list[dict[str, Any]] = []
    unmatched_pos_tracks: list[tuple[dict[str, Any], float]] = []
    by_movement: dict[int, tuple[float, dict[str, Any]]] = {}

    for tr in album_tracks:
        found = identifier.identify(observation_from_deezer(tr, album_data))
        if found.work_id != work["id"]:
            continue
        strength = float(found.strength)
        tr_entry = {
            "deezer_id": str(tr.get("id") or ""),
            "title": collapse_text(tr.get("title") or ""),
            "duration": int(tr.get("duration") or 0),
            "isrc": str(tr.get("isrc") or "").strip().upper() or None,
            "track_position": int(tr.get("track_position") or 0) or None,
            "disk_number": int(tr.get("disk_number") or 1),
            "score": strength,
            "evidence": found.evidence(),
        }
        mvt_pos = assign_movement(found.claims, movements)
        if mvt_pos is not None:
            tr_entry["movement_position"] = mvt_pos
            prev = by_movement.get(mvt_pos)
            if prev is None or strength > prev[0]:
                by_movement[mvt_pos] = (strength, tr_entry)
        else:
            unmatched_pos_tracks.append((tr_entry, strength))

    if not by_movement and not unmatched_pos_tracks:
        return None

    # Fill missing sequential movements from unmatched matched-work tracks in album track order.
    if unmatched_pos_tracks:
        unmatched_pos_tracks.sort(key=lambda pair: (pair[0]["disk_number"], pair[0].get("track_position") or 999))
        missing_positions = [
            int(m.get("position") or idx)
            for idx, m in enumerate(movements, start=1)
            if int(m.get("position") or idx) not in by_movement
        ]
        for (tr_entry, score), pos in zip(unmatched_pos_tracks, missing_positions):
            tr_entry["movement_position"] = pos
            by_movement[pos] = (score, tr_entry)

    matched_tracks = [by_movement[pos][1] for pos in sorted(by_movement)]
    if not matched_tracks:
        return None

    matched_positions = {int(t["movement_position"]) for t in matched_tracks}
    missing_movements = [
        {"position": int(m.get("position") or idx), "title": m.get("title") or f"Movement {idx}"}
        for idx, m in enumerate(movements, start=1)
        if int(m.get("position") or idx) not in matched_positions
    ]

    if not missing_movements:
        completeness = "complete"
    elif total_movements >= 3 and len(matched_tracks) == 1:
        completeness = "excerpt"
    else:
        completeness = "partial"

    album_title = collapse_text(album_data.get("title") or "")
    album_track_count = max(len(album_tracks), int(album_data.get("nb_tracks") or 0), len(matched_tracks))
    work_share = len(matched_tracks) / max(album_track_count, 1)
    is_compilation = parser.is_compilation_album_title(album_title) or (
        album_track_count >= 20 and work_share < 0.25 and bool(missing_movements)
    )

    performers = extract_performers(
        album_data,
        matched_tracks,
        composer,
        work,
        openopus_roles=openopus_roles,
        historical_composers=historical_composers,
    )
    release_year = _year_from_date(album_data.get("release_date"))
    cover = deezer.image(album_data, "cover") or str(album_data.get("cover_medium") or album_data.get("cover") or "")
    return {
        "release": {
            "id": str(album_data.get("id") or ""),
            "source": "deezer",
            "title": album_title,
            "label": collapse_text(album_data.get("label") or "") or None,
            "release_date": str(album_data.get("release_date") or "") or None,
            "year": release_year,
            "cover": cover,
            "nb_tracks": album_track_count,
            "completeness": completeness,
            "is_excerpt": completeness == "excerpt",
            "is_compilation": is_compilation,
            "matched_count": len(matched_tracks),
            "total_movements": total_movements,
            "tracks": matched_tracks,
            "missing_movements": missing_movements,
        },
        "performers": performers,
        "year": release_year,
        "isrcs": {t["isrc"] for t in matched_tracks if t.get("isrc")},
        "durations_by_pos": {int(t["movement_position"]): int(t["duration"]) for t in matched_tracks if t.get("duration")},
        "mean_score": sum(t["score"] for t in matched_tracks) / len(matched_tracks),
    }


def _performer_signature(performers: list[dict[str, Any]]) -> set[str]:
    return {fold_text(p.get("name")) for p in performers if fold_text(p.get("name"))}


def _is_same_performance(a: dict[str, Any], b: dict[str, Any]) -> tuple[bool, str]:
    isrc_a = a["isrcs"]
    isrc_b = b["isrcs"]
    if isrc_a and isrc_b:
        overlap = isrc_a & isrc_b
        min_len = min(len(isrc_a), len(isrc_b))
        if overlap and (len(overlap) >= max(2, min_len * 0.5) or (min_len == 1 and len(overlap) == 1)):
            return True, "isrc_overlap"

    sig_a = _performer_signature(a["performers"])
    sig_b = _performer_signature(b["performers"])
    if not sig_a or sig_a != sig_b:
        return False, "different_performers"

    durs_a = a["durations_by_pos"]
    durs_b = b["durations_by_pos"]
    shared_pos = set(durs_a) & set(durs_b)
    if not shared_pos:
        return False, "no_shared_movements"
    for pos in shared_pos:
        da = durs_a[pos]
        db = durs_b[pos]
        if da > 0 and db > 0 and abs(da - db) > max(5, 0.025 * max(da, db)):
            return False, "duration_mismatch"
    return True, "performers_and_durations"


def merge_reissues(
    candidates: list[dict[str, Any]],
    *,
    work_id: str,
) -> list[dict[str, Any]]:
    """Group release candidates into Recording objects, merging reissues cleanly."""
    groups: list[list[dict[str, Any]]] = []
    merge_notes: list[str] = []
    for cand in candidates:
        placed = False
        for group in groups:
            same, reason = _is_same_performance(group[0], cand)
            if same:
                group.append(cand)
                merge_notes.append(f"{cand['release']['id']}->{group[0]['release']['id']}:{reason}")
                placed = True
                break
        if not placed:
            groups.append([cand])

    recordings: list[dict[str, Any]] = []
    completeness_rank = {"complete": 0, "partial": 1, "excerpt": 2}
    for group in groups:
        group.sort(
            key=lambda item: (
                item["release"]["is_compilation"],
                completeness_rank.get(item["release"]["completeness"], 3),
                -item["release"]["matched_count"],
                item["year"] if item["year"] is not None else 9999,
                -item["mean_score"],
            )
        )
        primary = group[0]
        rel = primary["release"]
        releases = [item["release"] for item in group]
        rec_seed = f"{work_id}:{rel['id']}"
        rec_id = f"rec:{hashlib.sha1(rec_seed.encode('utf-8'), usedforsecurity=False).hexdigest()[:14]}"
        recordings.append({
            "id": rec_id,
            "work_id": work_id,
            "performers": primary["performers"],
            "performers_summary": ", ".join(p["name"] for p in primary["performers"][:3]) or "Unknown performers",
            "year": primary["year"],
            "label": rel.get("label"),
            "cover": rel.get("cover"),
            "completeness": rel["completeness"],
            "is_excerpt": rel["is_excerpt"],
            "is_compilation": rel["is_compilation"],
            "matched_count": rel["matched_count"],
            "total_movements": rel["total_movements"],
            "missing_movements": rel["missing_movements"],
            "primary_release": rel,
            "releases": releases,
            "reissue_count": len(releases),
            "merge_reasons": merge_notes,
            "audio_status": {"status": "unknown"},
        })

    recordings.sort(
        key=lambda rec: (
            rec["is_compilation"],
            completeness_rank.get(rec["completeness"], 3),
            -rec["matched_count"],
            -rec["reissue_count"],
            rec["year"] if rec["year"] is not None else 9999,
        )
    )
    return recordings


def _build_deezer_queries(work: dict[str, Any], composer: dict[str, Any]) -> list[str]:
    surname = collapse_text(composer.get("short_name") or "").split()[-1] if composer else ""
    if not surname and composer:
        surname = collapse_text(composer.get("name") or "").split()[-1]
    cat = collapse_text(work.get("catalogue_number") or "")
    title = collapse_text(work.get("title") or "")
    nickname = collapse_text(work.get("nickname") or "")

    queries: list[str] = []
    if surname and cat:
        queries.append(f"{surname} {cat}")
    short_title = re.sub(r"\([^)]*\)", "", title).split(",")[0].strip()
    if surname and short_title:
        q2 = f"{surname} {short_title}"
        if q2 not in queries:
            queries.append(q2)
    if not queries and title:
        queries.append(title)
    if nickname and surname and len(queries) < 2:
        q3 = f"{surname} {nickname}"
        if q3 not in queries:
            queries.append(q3)
    return queries[:2]


def _work_run(
    album_data: dict[str, Any],
    album_tracks: list[dict[str, Any]],
    work: dict[str, Any],
    identifier: WorkIdentifier,
) -> list[dict[str, Any]]:
    """The longest run of consecutive album tracks identified as ``work``."""
    ordered = sorted(
        album_tracks,
        key=lambda t: (int(t.get("disk_number") or 1), int(t.get("track_position") or 0)),
    )
    best: list[dict[str, Any]] = []
    run: list[dict[str, Any]] = []
    for tr in ordered:
        found = identifier.identify(observation_from_deezer(tr, album_data))
        if found.work_id == work["id"]:
            run.append({
                **tr,
                "_score": float(found.strength),
                "_movement_title": found.claims.movement_text or collapse_text(tr.get("title") or ""),
            })
            if len(run) > len(best):
                best = list(run)
        else:
            run = []
    return best


def infer_movements_from_releases(
    albums: list[tuple[dict[str, Any], list[dict[str, Any]]]],
    work: dict[str, Any],
    *,
    identifier: WorkIdentifier,
) -> list[dict[str, Any]]:
    """A movement list for a work the catalogue has none for, read off its releases.

    Each release contributes the length of its longest run of tracks that belong
    to the work. The length most releases agree on (the longer one on a tie) is
    the number of movements. Each movement's title is the one most of those
    releases give at that position (the best-matching release breaks a tie,
    so one mislabelled release cannot reorder the work), and each duration is
    the median over them. Returns ``[]`` when no release holds the work.

    Only tracks identified as this work count: a release of another
    composer's work of the same name is a different work, not a vote.
    """
    runs = [run for alb, tracks in albums if (run := _work_run(alb, tracks, work, identifier))]
    if not runs:
        return []
    counts: dict[int, int] = {}
    for run in runs:
        counts[len(run)] = counts.get(len(run), 0) + 1
    size = max(counts, key=lambda n: (counts[n], n))
    agreeing = [run for run in runs if len(run) == size]
    reference = max(agreeing, key=lambda run: sum(t["_score"] for t in run) / len(run))
    movements: list[dict[str, Any]] = []
    for idx, track in enumerate(reference, start=1):
        durations = sorted(int(run[idx - 1].get("duration") or 0) for run in agreeing if run[idx - 1].get("duration"))
        if size > 1:
            votes: dict[str, list[str]] = {}
            for run in agreeing:
                candidate = str(run[idx - 1]["_movement_title"])
                votes.setdefault(fold_text(candidate), []).append(candidate)
            own = str(track["_movement_title"])
            winner = max(votes.values(), key=lambda group: (len(group), fold_text(group[0]) == fold_text(own)))
            title = own if fold_text(winner[0]) == fold_text(own) else winner[0]
        else:
            title = str(work.get("title") or "")
        movements.append({
            "position": idx,
            "title": title,
            "titles": {"en": title},
            "attacca_next": False,
            **({"duration": durations[len(durations) // 2]} if durations else {}),
        })
    return movements


def fetch_work_interpretations(
    work: dict[str, Any],
    composer: dict[str, Any],
    *,
    catalogue: Any,
    force_refresh: bool = False,
) -> dict[str, Any]:
    """List interpretations of ``work`` from Deezer track search, grouped and merged."""
    work_id = work["id"]
    if not force_refresh:
        cached = catalogue.get_cached_interpretations(work_id)
        if cached is not None:
            recordings = cached.get("recordings") or []
            statuses = catalogue.get_recording_statuses([r["id"] for r in recordings])
            for rec in recordings:
                rec["audio_status"] = statuses.get(rec["id"], {"status": "unknown"})
            return {**cached, "cached": True}

    queries = _build_deezer_queries(work, composer)
    sources_tried: list[str] = []
    raw_tracks: dict[str, dict[str, Any]] = {}
    for query in queries:
        for page_index in (0, 100, 200):
            try:
                page = deezer.search_tracks_page(query, limit=100, index=page_index)
                sources_tried.append(f"deezer:search:{query}@{page_index}")
            except Exception as exc:
                logger.info("Deezer search failed for %r @%s: %s", query, page_index, exc)
                break
            rows = page.get("data") if isinstance(page.get("data"), list) else []
            for row in rows:
                if isinstance(row, dict) and row.get("id"):
                    raw_tracks[str(row["id"])] = row
            if len(rows) < 100:
                break
        if len(raw_tracks) >= 120:
            break

    identifier = WorkIdentifier(catalogue)
    album_buckets: dict[str, list[dict[str, Any]]] = {}
    trace_candidates: list[dict[str, Any]] = []
    for tr in raw_tracks.values():
        album = tr.get("album") if isinstance(tr.get("album"), dict) else {}
        aid = str(album.get("id") or "")
        if not aid:
            continue
        found = identifier.identify(observation_from_deezer(tr))
        # A search row carries little: keep a track the row cannot tell from this
        # work, and let its release, read in full below, decide.
        kept = found.work_id == work_id or (not found.verdict.resolved and work_id in found.verdict.front)
        if len(trace_candidates) < 30:
            trace_candidates.append({
                "track_id": str(tr.get("id")),
                "album_id": aid,
                "title": tr.get("title"),
                "matched": kept,
                "identified_as": found.work_id,
                "score": found.strength,
                "movement_index": found.movement,
                "evidence": found.evidence(),
            })
        if kept:
            album_buckets.setdefault(aid, []).append({**tr, "_score": float(found.strength)})

    # Prioritize candidate albums with more matched movements and higher score.
    ranked_album_ids = sorted(
        album_buckets,
        key=lambda aid: (-len(album_buckets[aid]), -max(t["_score"] for t in album_buckets[aid])),
    )[:18]

    album_details: dict[str, tuple[dict[str, Any], list[dict[str, Any]]]] = {}
    if ranked_album_ids:
        def load_album(aid: str) -> tuple[str, dict[str, Any], list[dict[str, Any]]]:
            alb = deezer.album(aid)
            tr_page = deezer.album_tracks(aid)
            tr_rows = tr_page.get("data") if isinstance(tr_page.get("data"), list) else []
            return aid, alb if isinstance(alb, dict) else {}, [r for r in tr_rows if isinstance(r, dict)]

        with ThreadPoolExecutor(max_workers=min(6, len(ranked_album_ids))) as pool:
            futures = [pool.submit(load_album, aid) for aid in ranked_album_ids]
            for future in as_completed(futures):
                try:
                    aid, alb, tr_rows = future.result()
                    if alb.get("id") and tr_rows:
                        album_details[aid] = (alb, tr_rows)
                        sources_tried.append(f"deezer:album:{aid}")
                except Exception as exc:
                    logger.debug("Deezer album inspect failed: %s", exc)

    inferred_movements = False
    # Movements read off releases are read again when the listener asks for a
    # fresh search; curated and MusicBrainz movements are never replaced.
    reinfer = force_refresh and work.get("movements_source") == "recordings"
    if album_details and (not work.get("movements") or reinfer):
        movements = infer_movements_from_releases(
            [album_details[aid] for aid in ranked_album_ids if aid in album_details],
            work,
            identifier=identifier,
        )
        if movements:
            work = {**work, "movements": movements, "movements_source": "recordings"}
            catalogue.set_work_movements(work_id, movements, "recordings")
            inferred_movements = True
            sources_tried.append(f"movements:inferred:{len(movements)}")

    # Collect performer names once for optional Open Opus role lookup.
    candidate_names: list[str] = []
    for alb, _ in album_details.values():
        for contrib in alb.get("contributors") or []:
            if isinstance(contrib, dict) and contrib.get("name"):
                candidate_names.append(str(contrib["name"]))
    openopus_roles: dict[str, str] = {}
    if candidate_names:
        try:
            openopus_roles = openopus.lookup_performer_roles(sorted(set(candidate_names))[:40])
            if openopus_roles:
                sources_tried.append("openopus:performer_list")
        except Exception:
            openopus_roles = {}

    historical_composers = catalogue.historical_composer_names()
    release_candidates: list[dict[str, Any]] = []
    for aid in ranked_album_ids:
        if aid not in album_details:
            continue
        alb, tr_rows = album_details[aid]
        cand = _build_release_candidate(
            alb,
            tr_rows,
            work,
            composer,
            identifier=identifier,
            openopus_roles=openopus_roles,
            historical_composers=historical_composers,
        )
        if cand is not None:
            release_candidates.append(cand)

    recordings = merge_reissues(release_candidates, work_id=work_id)
    for rec in recordings:
        for perf in rec.get("performers") or []:
            catalogue.upsert_performer(perf)

    statuses = catalogue.get_recording_statuses([r["id"] for r in recordings])
    for rec in recordings:
        rec["audio_status"] = statuses.get(rec["id"], {"status": "unknown"})

    result = {
        "work_id": work_id,
        "movements": work.get("movements") if inferred_movements else None,
        "queries": queries,
        "recordings": recordings,
        "total_albums_examined": len(album_details),
        "identification_version": IDENTIFICATION_VERSION,
        "cached": False,
    }
    catalogue.set_cached_interpretations(work_id, result)
    record_trace(
        kind="interpretation_grouping",
        work_id=work_id,
        sources_tried=sources_tried,
        candidates=trace_candidates,
        outcome="found" if recordings else "empty",
        reason=f"Grouped {len(album_details)} Deezer albums into {len(recordings)} recording(s)",
        extra={"queries": queries, "recording_count": len(recordings)},
        catalogue=catalogue,
    )
    return result
