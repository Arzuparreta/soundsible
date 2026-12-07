"""Persistent federated artist similarity graph, consensus scoring, MMR, and release projection."""

from __future__ import annotations

import datetime
import logging
import math
import threading
import time
from typing import Any

from shared import related_work
from shared.database import instance_db
from shared.artist_aliases import deezer_artist_members, primary_deezer_artist
from shared.deezer_catalog import (
    literal_artist_key,
    main_contributors,
    related_artist_evidence,
    select_artist_matches,
)
from shared.main.discovery_intelligence import (
    artist_recommendation_multiplier,
    is_artist_demoted,
)
from shared.providers import deezer
from shared.text_utils import fold_text, identity_key

logger = logging.getLogger(__name__)

_RELATED_TTL_SEC = 21 * 86400
_RELEASES_TTL_SEC = 24 * 3600
_ALLOWED_RECORD_TYPES = frozenset({"album", "ep", "single"})
_RECENT_BADGE_DAYS = 30
_RECORD_TYPE_PRIORITY = {"album": 2, "ep": 1, "single": 0}
_FULL_RELEASE_PREFER_DAYS = 30

_PROVIDER_WEIGHTS = {
    "deezer": 1.00,
    "lastfm": 1.00,
    "listenbrainz": 1.10,
    "youtube": 0.65,
}

_INFLIGHT_LOCK = threading.Lock()
_RELEASES_INFLIGHT: set[str] = set()


def _safe_int(value: object, default: int = 0) -> int:
    if isinstance(value, bool):
        return default
    try:
        return int(value or default)
    except (TypeError, ValueError):
        return default


def _parse_release_date(value: object) -> datetime.date | None:
    text = str(value or "").strip()
    if not text:
        return None
    try:
        return datetime.date.fromisoformat(text)
    except ValueError:
        return None


def _node_from_deezer_row(row: dict[str, Any], *, now: int) -> dict[str, Any] | None:
    aid = primary_deezer_artist(str(row.get("id") or "").strip())
    name = str(row.get("name") or "").strip()
    if not aid.isdigit() or not name:
        return None
    return {
        "deezer_artist_id": aid,
        "name": name,
        "literal_key": literal_artist_key(name),
        "folded_key": fold_text(name),
        "nb_fan": max(0, _safe_int(row.get("nb_fan"), 0)),
        "picture_url": deezer.image(row, "picture"),
        "updated_at": now,
    }


def resolve_artist_node(
    name: str,
    *,
    deezer_id: str = "",
    deadline: float | None = None,
    now: int | None = None,
) -> dict[str, Any] | None:
    """Resolve an artist name or Deezer ID using instance.db first, then Deezer."""
    now_ts = int(now if now is not None else time.time())
    db = instance_db()
    clean_id = primary_deezer_artist(str(deezer_id or "").strip())
    clean_name = str(name or "").strip()
    lit = literal_artist_key(clean_name)
    folded = fold_text(clean_name)

    if clean_id.isdigit():
        existing = db.get_graph_nodes_by_ids([clean_id]).get(clean_id)
        if existing:
            return existing
        if clean_name and lit and folded:
            stub = {
                "deezer_artist_id": clean_id,
                "name": clean_name,
                "literal_key": lit,
                "folded_key": folded,
                "nb_fan": 0,
                "picture_url": "",
                "updated_at": now_ts,
            }
            db.upsert_graph_nodes([stub], now=now_ts)
            return db.get_graph_nodes_by_ids([clean_id]).get(clean_id) or stub

    if not lit or not folded:
        return None

    cached = db.find_graph_node_by_literal(lit)
    if cached:
        cached_id = str(cached["deezer_artist_id"])
        primary = primary_deezer_artist(cached_id)
        if primary == cached_id:
            return cached
        return resolve_artist_node(clean_name, deezer_id=primary, deadline=deadline, now=now_ts)


    if deadline is not None:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            return None
        timeout = min(3.0, remaining)
    else:
        timeout = 5.0

    try:
        rows = deezer.search_artists(clean_name, timeout=timeout)
    except deezer.DeezerQuotaError:
        raise
    except Exception:
        return None
    valid = [r for r in rows if isinstance(r, dict) and str(r.get("id") or "").strip().isdigit()]
    exact = select_artist_matches(clean_name, valid, fans_key="nb_fan")
    if not exact:
        return None
    node = _node_from_deezer_row(exact[0], now=now_ts)
    if not node:
        return None
    db.upsert_graph_nodes([node], now=now_ts)
    return db.get_graph_nodes_by_ids([node["deezer_artist_id"]]).get(node["deezer_artist_id"]) or node


def sync_related_artists(
    seed_nodes: list[dict[str, Any]],
    *,
    ttl_sec: int = _RELATED_TTL_SEC,
    max_sync: int = 6,
    deadline: float | None = None,
    now: int | None = None,
) -> bool:
    """Incrementally hydrate Deezer related-artist edges into instance.db within quota budget."""
    now_ts = int(now if now is not None else time.time())
    db = instance_db()
    synced = 0
    failed = False
    seen: set[str] = set()

    for node in seed_nodes:
        aid = primary_deezer_artist(str(node.get("deezer_artist_id") or "").strip())
        if not aid.isdigit() or aid in seen:
            continue
        seen.add(aid)
        last_sync = _safe_int(node.get("related_synced_at"), 0)
        if last_sync > 0 and (now_ts - last_sync) <= ttl_sec:
            continue
        if synced >= max_sync:
            break
        if deadline is not None:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                failed = True
                break
            timeout = min(3.0, remaining)
        else:
            timeout = 5.0
        synced += 1
        try:
            rows = related_artist_evidence(aid, timeout=timeout)
        except deezer.DeezerQuotaError:
            failed = True
            break
        except Exception:
            failed = True
            continue
        target_nodes: list[dict[str, Any]] = []
        edges: list[tuple[str, int, float]] = []
        rank_pos = 0
        targets_seen = {aid}
        for row in rows:
            target = _node_from_deezer_row(row, now=now_ts)
            if not target:
                continue
            tid = target["deezer_artist_id"]
            if tid in targets_seen:
                continue
            targets_seen.add(tid)
            rank_pos += 1
            target_nodes.append(target)
            weight = _PROVIDER_WEIGHTS["deezer"] / math.log2(1.0 + rank_pos)
            edges.append((tid, rank_pos, round(weight, 6)))
        if target_nodes:
            db.upsert_graph_nodes(target_nodes, now=now_ts)
        db.replace_similarity_edges(aid, "deezer", edges, now_ts)
    return failed


def related_artist_rows(
    artist_id: str, limit: int, *, timeout: float = 3,
    node: dict[str, Any] | None = None,
) -> list[dict[str, Any]]:
    """Reuse fresh Deezer graph evidence for recommendation consumers."""
    artist_id = primary_deezer_artist(artist_id)
    db = instance_db()
    node = node or db.get_graph_nodes_by_ids([artist_id]).get(artist_id)
    synced = int(node.get("related_synced_at") or 0) if node else 0
    if synced and limit <= deezer.RELATED_ARTIST_LIMIT and time.time() - synced <= _RELATED_TTL_SEC:
        edges = db.get_similarity_edges_for_sources([artist_id], providers=["deezer"])
        edges.sort(key=lambda edge: edge["rank_pos"])
        ids = [str(edge["target_artist_id"]) for edge in edges[:limit]]
        peers = db.get_graph_nodes_by_ids(ids)
        if all(peer in peers for peer in ids):
            return [
                {"id": peer, "name": peers[peer]["name"], "picture": peers[peer]["picture_url"]}
                for peer in ids
            ]
    return related_artist_evidence(artist_id, limit, timeout=timeout)


def youtube_mix_edges(metadata, seed_nodes: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Project public mixes through this account's private artist attribution."""
    if not metadata or not getattr(metadata, "tracks", None) or not seed_nodes:
        return []
    db = instance_db()
    seed_ids_by_literal: dict[str, set[str]] = {}
    for node in seed_nodes:
        literal = str(node.get("literal_key") or "")
        artist_id = str(node.get("deezer_artist_id") or "")
        if literal and artist_id.isdigit():
            seed_ids_by_literal.setdefault(literal, set()).add(artist_id)
    seed_by_literal = {literal: next(iter(ids)) for literal, ids in seed_ids_by_literal.items() if len(ids) == 1}
    if not seed_by_literal:
        return []

    seeds_by_video: dict[str, set[str]] = {}
    for track in metadata.tracks:
        if getattr(track, "media_kind", None) == "podcast_episode":
            continue
        vid = str(getattr(track, "youtube_id", "") or "").strip()
        if not vid:
            continue
        lit = literal_artist_key(getattr(track, "album_artist", None) or getattr(track, "artist", None) or "")
        seed_id = seed_by_literal.get(lit)
        if seed_id and (vid in seeds_by_video or len(seeds_by_video) < 200):
            seeds_by_video.setdefault(vid, set()).add(seed_id)
    vid_to_seed = {vid: next(iter(seeds)) for vid, seeds in seeds_by_video.items() if len(seeds) == 1}
    if not vid_to_seed:
        return []

    # Even a partial mix provides evidence for this projection.
    cached_mixes = related_work.cached_many(vid_to_seed, min_coverage=0)
    if not cached_mixes:
        return []

    candidate_literals: set[str] = set()
    parsed_pairs: list[tuple[str, str, int]] = []
    for vid, rows in cached_mixes.items():
        seed_id = vid_to_seed.get(vid)
        if not seed_id or not isinstance(rows, list):
            continue
        for pos, row in enumerate(rows[:15], start=1):
            if not isinstance(row, dict):
                continue
            if row.get("artist_is_channel"):
                continue
            artist_name = str(row.get("artist") or row.get("channel") or row.get("uploader") or "").strip()
            lit = literal_artist_key(artist_name)
            if not lit:
                continue
            candidate_literals.add(lit)
            parsed_pairs.append((seed_id, lit, pos))

    if not parsed_pairs:
        return []
    resolved_targets = db.find_graph_nodes_by_literals(candidate_literals)
    if not resolved_targets:
        return []

    positions: dict[tuple[str, str], int] = {}
    for seed_id, lit, pos in parsed_pairs:
        target = resolved_targets.get(lit)
        if not target:
            continue
        target_id = str(target.get("deezer_artist_id") or "")
        if not target_id or target_id == seed_id:
            continue
        edge = (seed_id, target_id)
        positions[edge] = min(pos, positions.get(edge, pos))
    return [
        {"source_artist_id": seed, "target_artist_id": target, "provider": "youtube",
         "weight": round(_PROVIDER_WEIGHTS["youtube"] / math.log2(1.0 + pos), 6)}
        for (seed, target), pos in positions.items()
    ]


def impression_fatigue_multiplier(
    impression: dict[str, Any] | None,
    *,
    now: int | None = None,
) -> float:
    """Return [0.2..1.0] exposure cooling factor; resets to 1.0 after positive interaction."""
    if not impression:
        return 1.0
    last_shown = _safe_int(impression.get("last_shown_at"), 0)
    last_interacted = _safe_int(impression.get("last_interacted_at"), 0)
    shown_count = max(0, _safe_int(impression.get("shown_count"), 0))
    if shown_count <= 0 or last_interacted >= last_shown:
        return 1.0
    now_ts = int(now if now is not None else time.time())
    age_days = max(0.0, (now_ts - last_shown) / 86400.0)
    effective_shows = shown_count * math.pow(0.5, age_days / 10.0)
    return 1.0 / (1.0 + 0.50 * effective_shows)


def score_consensus_candidates(
    seed_weights: dict[str, float],
    seed_names_by_id: dict[str, str],
    *,
    exclude_artist_ids: set[str] | None = None,
    exclude_folded_names: set[str] | None = None,
    extra_candidate_boosts: dict[str, tuple[float, str, str]] | None = None,
    local_edges: list[dict[str, Any]] | None = None,
    impressions: dict[str, dict[str, Any]] | None = None,
    now: int | None = None,
    limit: int = 40,
) -> list[dict[str, Any]]:
    """Rank outward candidate artists by multi-seed consensus, provider diversity, and hub IDF."""
    if not seed_weights:
        return []
    now_ts = int(now if now is not None else time.time())
    db = instance_db()
    max_seed_w = max((float(w) for w in seed_weights.values()), default=1.0) or 1.0
    norm_weights = {sid: max(0.0, float(w)) / max_seed_w for sid, w in seed_weights.items()}

    edges = [*db.get_similarity_edges_for_sources(seed_weights.keys()), *(local_edges or ())]
    excluded_ids = set(exclude_artist_ids or ()) | set(seed_weights.keys())
    excluded_names = set(exclude_folded_names or ()) | {
        fold_text(name) for name in seed_names_by_id.values() if fold_text(name)
    }

    seed_best_edge: dict[str, dict[str, float]] = {}
    candidate_providers: dict[str, set[str]] = {}
    for row in edges:
        src = str(row.get("source_artist_id") or "").strip()
        dst = str(row.get("target_artist_id") or "").strip()
        prov = str(row.get("provider") or "").strip()
        weight = float(row.get("weight") or 0.0)
        if not src or not dst or dst in excluded_ids or weight <= 0:
            continue
        per_seed = seed_best_edge.setdefault(dst, {})
        if weight > per_seed.get(src, 0.0):
            per_seed[src] = weight
        if prov:
            candidate_providers.setdefault(dst, set()).add(prov)

    if extra_candidate_boosts:
        for dst, (boost_w, prov, sample_seed) in extra_candidate_boosts.items():
            if not dst or dst in excluded_ids or boost_w <= 0:
                continue
            per_seed = seed_best_edge.setdefault(dst, {})
            anchor = sample_seed if sample_seed in norm_weights else f"__ext__{prov or 'cf'}"
            if boost_w > per_seed.get(anchor, 0.0):
                per_seed[anchor] = float(boost_w)
            if prov:
                candidate_providers.setdefault(dst, set()).add(prov)

    if not seed_best_edge:
        return []

    candidate_ids = list(seed_best_edge.keys())
    nodes = db.get_graph_nodes_by_ids(candidate_ids)
    in_degrees = db.get_target_in_degrees(candidate_ids)

    scored: list[dict[str, Any]] = []
    for cid in candidate_ids:
        node = nodes.get(cid)
        if not node:
            continue
        name = str(node.get("name") or "").strip()
        folded = str(node.get("folded_key") or fold_text(name))
        if not name or not folded or folded in excluded_names:
            continue

        contributions: dict[str, float] = {}
        for sid, edge_w in seed_best_edge[cid].items():
            seed_w = norm_weights.get(sid, 1.0)
            contributions[sid] = seed_w * edge_w

        base_vote = sum(contributions.values())
        if base_vote <= 0:
            continue

        supporting_seeds = len(contributions)
        distinct_providers = len(candidate_providers.get(cid, {"deezer"}))
        consensus = 1.0 + 0.35 * math.log(max(1, supporting_seeds)) + 0.25 * max(0, distinct_providers - 1)

        in_deg = max(1, in_degrees.get(cid, 1))
        nb_fan = max(0, _safe_int(node.get("nb_fan"), 0))
        deg_factor = 1.0 / (math.log2(2.0 + in_deg) ** 0.35)
        fan_excess = max(0.0, math.log10(max(1, nb_fan)) - 5.5)
        fan_factor = 1.0 / (1.0 + 0.12 * fan_excess)
        hub_penalty = deg_factor * fan_factor

        feedback_mult = artist_recommendation_multiplier(name, deezer_artist_id=cid)
        demoted = is_artist_demoted(name, deezer_artist_id=cid)
        imp = impressions.get(f"deezer:artist:{cid}") if impressions else None
        fatigue = impression_fatigue_multiplier(imp, now=now_ts)

        final_score = base_vote * consensus * hub_penalty * feedback_mult * fatigue
        seed_contributions = {sid: contrib for sid, contrib in contributions.items() if sid in seed_names_by_id}
        top_seed_id = max(seed_contributions, key=lambda sid: seed_contributions[sid]) if seed_contributions else ""
        reason_artist = seed_names_by_id.get(top_seed_id, "")

        scored.append({
            "id": f"deezer:artist:{cid}",
            "type": "artist",
            "source": "deezer",
            "title": name,
            "artist": name,
            "cover": str(node.get("picture_url") or ""),
            "external_ids": {"deezer_artist_id": cid},
            "reason_artist": reason_artist,
            "score": round(final_score, 6),
            "supporting_seeds": supporting_seeds,
            "distinct_providers": distinct_providers,
            "nb_fan": nb_fan,
            "_supporting_seed_ids": set(contributions.keys()),
            "_demoted": demoted,
        })

    scored.sort(
        key=lambda item: (
            not item["_demoted"],
            float(item["score"]),
            int(item["supporting_seeds"]),
            int(item["nb_fan"]),
        ),
        reverse=True,
    )
    return scored[:limit]


def _jaccard(a: set[str], b: set[str]) -> float:
    if not a or not b:
        return 0.0
    union = len(a | b)
    return (len(a & b) / union) if union else 0.0


def select_mmr_diverse(
    candidates: list[dict[str, Any]],
    *,
    limit: int = 10,
    lam: float = 0.72,
    neighbor_sets: dict[str, set[str]] | None = None,
) -> list[dict[str, Any]]:
    """Diversify consensus candidates via Maximal Marginal Relevance over graph neighborhoods."""
    if not candidates or limit <= 0:
        return []
    eligible = [c for c in candidates if not c.get("_demoted")]
    demoted = [c for c in candidates if c.get("_demoted")]
    if len(eligible) <= 1:
        combined = [*eligible, *demoted]
        return combined[:limit]

    cids = [str(c["external_ids"]["deezer_artist_id"]) for c in eligible]
    if neighbor_sets is None:
        edges = instance_db().get_similarity_edges_for_sources(cids)
        neighbor_sets = {}
        for row in edges:
            src = str(row.get("source_artist_id") or "")
            dst = str(row.get("target_artist_id") or "")
            if src and dst:
                neighbor_sets.setdefault(src, set()).add(dst)

    contexts: dict[str, set[str]] = {}
    for cand in eligible:
        cid = str(cand["external_ids"]["deezer_artist_id"])
        supporters = set(cand.get("_supporting_seed_ids") or ())
        contexts[cid] = supporters | set(neighbor_sets.get(cid, ())) | {cid}

    max_score = max((float(c.get("score") or 0.0) for c in eligible), default=1.0) or 1.0
    pool = list(eligible)
    selected: list[dict[str, Any]] = []

    while pool and len(selected) < limit:
        best_idx = 0
        best_mmr = -1e9
        for idx, cand in enumerate(pool):
            cid = str(cand["external_ids"]["deezer_artist_id"])
            rel = float(cand.get("score") or 0.0) / max_score
            if not selected:
                mmr = rel
            else:
                max_sim = max(
                    _jaccard(
                        contexts[cid],
                        contexts[str(sel["external_ids"]["deezer_artist_id"])],
                    )
                    for sel in selected
                )
                mmr = lam * rel - (1.0 - lam) * max_sim
            if mmr > best_mmr:
                best_mmr = mmr
                best_idx = idx
        selected.append(pool.pop(best_idx))

    if len(selected) < limit and demoted:
        selected.extend(demoted[: limit - len(selected)])
    return selected


def select_2hop_exploration(
    seed_ids: list[str],
    hop1_ids: set[str],
    *,
    exclude_artist_ids: set[str],
    exclude_folded_names: set[str],
    seed_names_by_id: dict[str, str],
    impressions: dict[str, dict[str, Any]] | None = None,
    limit: int = 2,
) -> list[dict[str, Any]]:
    """Select unseen 2nd-hop graph candidates supported by >= 2 hop-1 neighbors (zero network)."""
    if not seed_ids or not hop1_ids or limit <= 0:
        return []
    db = instance_db()
    rows = db.get_2hop_candidates(seed_ids, hop1_ids, limit=limit * 6)
    if not rows:
        return []
    nodes = db.get_graph_nodes_by_ids([str(r["target_artist_id"]) for r in rows])
    out: list[dict[str, Any]] = []
    for row in rows:
        if len(out) >= limit:
            break
        cid = str(row["target_artist_id"])
        if cid in exclude_artist_ids:
            continue
        node = nodes.get(cid)
        if not node:
            continue
        name = str(node.get("name") or "").strip()
        folded = str(node.get("folded_key") or fold_text(name))
        if not name or not folded or folded in exclude_folded_names:
            continue
        if is_artist_demoted(name, deezer_artist_id=cid):
            continue
        if impressions and _safe_int((impressions.get(f"deezer:artist:{cid}") or {}).get("shown_count"), 0) > 0:
            continue
        sample_seed = str(row.get("sample_seed_id") or "")
        out.append({
            "id": f"deezer:artist:{cid}",
            "type": "artist",
            "source": "deezer",
            "title": name,
            "artist": name,
            "cover": str(node.get("picture_url") or ""),
            "external_ids": {"deezer_artist_id": cid},
            "reason_artist": seed_names_by_id.get(sample_seed, ""),
            "score": round(float(row.get("path_score") or 0.1), 6),
            "exploration": True,
        })
    return out


def select_diverse_track_anchors(
    profile_entries: list[Any],
    seed_nodes_by_key: dict[str, dict[str, Any]],
    *,
    limit: int = 3,
    lam: float = 0.72,
) -> list[Any]:
    """Select diverse taste anchors for 'More like X' shelves using MMR over graph neighborhoods."""
    if not profile_entries or limit <= 0:
        return []
    candidates = list(profile_entries[:15])
    if len(candidates) <= 1 or limit == 1:
        return candidates[:limit]

    seed_ids = [
        str(seed_nodes_by_key[e.artist_key]["deezer_artist_id"])
        for e in candidates
        if e.artist_key in seed_nodes_by_key
        and str(seed_nodes_by_key[e.artist_key].get("deezer_artist_id") or "").isdigit()
    ]
    edges = instance_db().get_similarity_edges_for_sources(seed_ids) if seed_ids else []
    neighbors_by_id: dict[str, set[str]] = {}
    for row in edges:
        src = str(row.get("source_artist_id") or "")
        dst = str(row.get("target_artist_id") or "")
        if src and dst:
            neighbors_by_id.setdefault(src, set()).add(dst)

    def context_for(entry) -> set[str]:
        node = seed_nodes_by_key.get(entry.artist_key)
        aid = str(node.get("deezer_artist_id") or "") if node else ""
        if aid and neighbors_by_id.get(aid):
            return neighbors_by_id[aid] | {aid}
        return {f"key:{entry.artist_key}"}

    contexts = {e.artist_key: context_for(e) for e in candidates}
    selected: list[Any] = []
    remaining = list(candidates)

    # Anchor 1: strongest long-term core (fallback effective_score).
    anchor1 = max(
        remaining,
        key=lambda e: (float(e.long_term_score), float(e.effective_score)),
    )
    selected.append(anchor1)
    remaining.remove(anchor1)

    if remaining and len(selected) < limit:
        # Anchor 2: active short-term interest distinct from Anchor 1 (falling back only when none are active).
        has_short_term = any(float(e.short_term_score) > 0 for e in remaining)
        if has_short_term:
            denom = max(float(e.short_term_score) for e in remaining) or 1.0
        else:
            denom = max((float(e.effective_score) for e in remaining), default=1.0) or 1.0

        def anchor2_rel(entry: Any) -> float:
            raw = float(entry.short_term_score) if has_short_term else float(entry.effective_score)
            return raw / denom

        best = max(
            remaining,
            key=lambda e: (
                lam * anchor2_rel(e)
                - (1.0 - lam) * _jaccard(contexts[e.artist_key], contexts[anchor1.artist_key])
            ),
        )
        selected.append(best)
        remaining.remove(best)

    while remaining and len(selected) < limit:
        max_eff = max((float(e.effective_score) for e in remaining), default=1.0) or 1.0
        best = max(
            remaining,
            key=lambda e: (
                lam * (float(e.effective_score) / max_eff)
                - (1.0 - lam) * max(_jaccard(contexts[e.artist_key], contexts[s.artist_key]) for s in selected)
            ),
        )
        selected.append(best)
        remaining.remove(best)

    return selected


def load_artist_discography(
    artist_id: str,
    *,
    owner_name: str = "",
    timeout: float = 5.0,
    ttl_sec: int = _RELEASES_TTL_SEC,
    now: int | None = None,
) -> list[dict]:
    """Read the full provider response shared by artist pages and release rails."""
    db = instance_db()
    artist_id = primary_deezer_artist(artist_id)
    members = deezer_artist_members(artist_id)
    now_ts = int(time.time() if now is None else now)
    snapshot = db.get_artist_discography(artist_id)
    if snapshot and now_ts - snapshot[0] <= ttl_sec:
        # Legacy snapshots carry no member evidence. Refresh a linked artist
        # immediately so an existing cache cannot hide the newly linked records.
        if len(members) == 1 or any(row.get("_artist_sources") == list(members) for row in snapshot[1]):
            if owner_name:
                db.mark_artist_discography_synced(artist_id, snapshot[0])
            return snapshot[1]

    deadline = time.monotonic() + timeout
    by_album: dict[str, dict] = {}
    for member in members:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise TimeoutError("Deezer discography request budget exhausted")
        response = deezer.artist_releases(member, timeout=remaining)
        raw_rows = response.get("data")
        if response.get("error") or not isinstance(raw_rows, list):
            raise ValueError("Invalid Deezer artist discography")
        for row in raw_rows:
            if isinstance(row, dict) and row.get("id"):
                by_album.setdefault(str(row["id"]), row)
    rows = list(by_album.values())
    if len(members) > 1 and rows:
        rows[0] = {**rows[0], "_artist_sources": list(members)}
    releases = []
    for row in rows:
        album_id = str(row.get("id") or "").strip()
        title = str(row.get("title") or "").strip()
        record_type = str(row.get("record_type") or "").strip().casefold() or "album"
        release_date = _parse_release_date(row.get("release_date"))
        if not album_id.isdigit() or not title or record_type not in _ALLOWED_RECORD_TYPES or release_date is None:
            continue
        artist = row.get("artist")
        credit = owner_name or (str(artist.get("name") or "") if isinstance(artist, dict) else "")
        releases.append({
            "deezer_album_id": album_id,
            "title": title,
            "artist_credit": credit,
            "record_type": record_type,
            "release_date": release_date.isoformat(),
            "cover_url": deezer.image(row, "cover"),
        })
    db.upsert_artist_releases(artist_id, releases, now_ts, discography=rows)
    return rows


def sync_artist_releases(
    artist_nodes: list[dict[str, Any]],
    *,
    ttl_sec: int = _RELEASES_TTL_SEC,
    max_sync: int = 8,
    deadline: float | None = None,
    now: int | None = None,
) -> tuple[bool, bool]:
    """Incrementally sync artist discographies into instance.db (single-flight per artist).

    Returns ``(failed, had_stale)``.
    """
    now_ts = int(now if now is not None else time.time())
    failed = False
    had_stale = False
    synced = 0
    seen: set[str] = set()

    for node in artist_nodes:
        aid = primary_deezer_artist(str(node.get("deezer_artist_id") or "").strip())
        owner_name = str(node.get("name") or "").strip()
        if not aid.isdigit() or aid in seen:
            continue
        seen.add(aid)
        last_sync = _safe_int(node.get("releases_synced_at"), 0)
        if last_sync > 0 and (now_ts - last_sync) <= ttl_sec:
            continue
        had_stale = True
        if synced >= max_sync:
            continue
        with _INFLIGHT_LOCK:
            if aid in _RELEASES_INFLIGHT:
                continue
            _RELEASES_INFLIGHT.add(aid)
        synced += 1
        try:
            if deadline is not None:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    failed = True
                    continue
                timeout = min(3.0, remaining)
            else:
                timeout = 5.0
            load_artist_discography(
                aid, owner_name=owner_name, timeout=timeout, ttl_sec=ttl_sec, now=now_ts,
            )
        except deezer.DeezerQuotaError:
            failed = True
            break
        except Exception:
            failed = True
        finally:
            with _INFLIGHT_LOCK:
                _RELEASES_INFLIGHT.discard(aid)

    return failed, had_stale


def _resolve_album_credit(
    album_id: str,
    fallback: str,
    *,
    deadline: float | None = None,
) -> str:
    if deadline is not None:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            return fallback
        timeout = min(3.0, remaining)
    else:
        timeout = 4.0
    try:
        album = deezer.album(album_id, timeout=timeout)
    except Exception:
        return fallback
    names = [name for _, name in main_contributors(album)] if isinstance(album, dict) else []
    credit = ", ".join(names) if len(names) > 1 else fallback
    if isinstance(album, dict) and not album.get("error"):
        try:
            instance_db().update_release_credit(album_id, credit)
        except Exception:
            pass
    return credit


def _record_type_priority(row: dict[str, Any]) -> int:
    rtype = str(row.get("record_type") or "album").strip().casefold()
    return _RECORD_TYPE_PRIORITY.get(rtype, 0)


def build_release_rail(
    artist_weights: dict[str, float],
    *,
    window_days: int,
    fallback_windows: tuple[int, ...] = (),
    min_items: int = 0,
    exclude_album_keys: set[str] | None = None,
    exclude_album_ids: set[str] | None = None,
    reason_by_artist: dict[str, str] | None = None,
    artist_names_by_id: dict[str, str] | None = None,
    max_per_artist: int = 2,
    prefer_full_release: bool = False,
    limit: int = 10,
    today: datetime.date | None = None,
    deadline: float | None = None,
    verify_credits: bool = True,
) -> list[dict[str, Any]]:
    """Project cached releases into a chronological release shelf shared by Home and Discover."""
    if not artist_weights or limit <= 0 or max_per_artist <= 0:
        return []
    ref_today = today or datetime.date.today()
    windows = (window_days, *(w for w in fallback_windows if w > window_days))
    max_window = max(windows)
    oldest_min_date = (ref_today - datetime.timedelta(days=max_window)).isoformat()
    max_date = ref_today.isoformat()

    rows = instance_db().get_artist_releases(artist_weights.keys(), min_release_date=oldest_min_date)
    if not rows:
        return []

    excluded_ids = set(exclude_album_ids or ())
    parsed_rows: list[tuple[datetime.date, float, int, dict[str, Any]]] = []
    for row in rows:
        rel_str = str(row.get("release_date") or "").strip()
        if not rel_str or rel_str > max_date or rel_str < oldest_min_date:
            continue
        rel_date = _parse_release_date(rel_str)
        if rel_date is None:
            continue
        owner_id = str(row.get("artist_deezer_id") or "").strip()
        title = str(row.get("title") or "").strip()
        owner_name = (artist_names_by_id or {}).get(owner_id) or str(row.get("artist_credit") or "").strip()
        album_num = _safe_int(row.get("deezer_album_id"), 0)
        album_id = str(album_num) if album_num > 0 else ""
        if not owner_id.isdigit() or not owner_name or not title or not album_id:
            continue
        if album_id in excluded_ids:
            continue
        if exclude_album_keys and identity_key(title, owner_name) in exclude_album_keys:
            continue
        affinity = float(artist_weights.get(owner_id, 0.0))
        parsed_rows.append((rel_date, affinity, album_num, row))

    if not parsed_rows:
        return []

    def select_for_window(days: int) -> list[tuple[datetime.date, float, int, dict[str, Any]]]:
        min_rel_date = ref_today - datetime.timedelta(days=days)
        qualifying = [entry for entry in parsed_rows if entry[0] >= min_rel_date]
        if not qualifying:
            return []

        seen_albums = set(excluded_ids)
        chosen_rows: list[tuple[datetime.date, float, int, dict[str, Any]]] = []
        if prefer_full_release:
            by_owner: dict[str, list[tuple[datetime.date, float, int, dict[str, Any]]]] = {}
            for entry in qualifying:
                by_owner.setdefault(str(entry[3].get("artist_deezer_id") or ""), []).append(entry)

            picked: list[tuple[datetime.date, float, int, dict[str, Any]]] = []
            for artist_rows in by_owner.values():
                artist_rows.sort(
                    key=lambda e: (e[0], _record_type_priority(e[3]), e[2]),
                    reverse=True,
                )
                cutoff_date = artist_rows[0][0] - datetime.timedelta(days=_FULL_RELEASE_PREFER_DAYS)
                recent = [e for e in artist_rows if e[0] >= cutoff_date]
                older = [e for e in artist_rows if e[0] < cutoff_date]
                recent.sort(
                    key=lambda e: (_record_type_priority(e[3]), e[0], e[2]),
                    reverse=True,
                )
                picked.extend([*recent, *older][:max_per_artist])

            picked.sort(key=lambda entry: entry[:3], reverse=True)
            for entry in picked:
                if len(chosen_rows) >= limit:
                    break
                album_id = str(entry[2])
                if album_id in seen_albums:
                    continue
                seen_albums.add(album_id)
                chosen_rows.append(entry)
            return chosen_rows

        qualifying.sort(key=lambda entry: entry[:3], reverse=True)
        per_artist: dict[str, int] = {}
        for entry in qualifying:
            if len(chosen_rows) >= limit:
                break
            album_id = str(entry[2])
            owner_id = str(entry[3].get("artist_deezer_id") or "")
            if album_id in seen_albums or per_artist.get(owner_id, 0) >= max_per_artist:
                continue
            seen_albums.add(album_id)
            per_artist[owner_id] = per_artist.get(owner_id, 0) + 1
            chosen_rows.append(entry)
        return chosen_rows

    target = min(limit, min_items) if min_items > 0 else 0
    chosen: list[tuple[datetime.date, float, int, dict[str, Any]]] = []
    for days in windows:
        cand = select_for_window(days)
        if len(cand) > len(chosen):
            chosen = cand
        if target <= 0 or len(chosen) >= target:
            break

    out: list[dict[str, Any]] = []
    for rel_date, _, album_num, row in chosen[:limit]:
        album_id = str(album_num)
        owner_id = str(row.get("artist_deezer_id") or "")
        title = str(row.get("title") or "").strip()
        owner_name = (artist_names_by_id or {}).get(owner_id) or str(row.get("artist_credit") or "").strip()

        credit = str(row.get("artist_credit") or "").strip() or owner_name
        if verify_credits and not row.get("credit_verified"):
            credit = _resolve_album_credit(album_id, owner_name, deadline=deadline)

        out.append({
            "id": f"deezer:album:{album_id}",
            "type": "album",
            "source": "deezer",
            "title": title,
            "artist": credit,
            "subtitle": credit,
            "cover": str(row.get("cover_url") or ""),
            "record_type": str(row.get("record_type") or "album"),
            "release_date": rel_date.isoformat(),
            "is_new": (ref_today - rel_date).days <= _RECENT_BADGE_DAYS,
            "external_ids": {"deezer_album_id": album_id, "deezer_artist_id": owner_id},
            "reason_artist": (reason_by_artist or {}).get(owner_id, ""),
        })

    return out
