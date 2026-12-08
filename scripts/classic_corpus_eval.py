#!/usr/bin/env python3
"""C0 measurement corpus harness for Soundsible Classic."""

from __future__ import annotations

import argparse
from collections import Counter
from datetime import datetime, timezone
import json
from pathlib import Path
import tempfile
import time
from typing import Any

from shared.classic import catalogue, identification, interpretations, resolver
from shared.classic.corpus import (
    CORPUS_GENRES,
    FIXTURE_ALBUM_MATCH_CASES,
    FIXTURE_TRACK_ASSIGNMENT_CASES,
    build_corpus_works,
)
from shared.classic.seed_data import SEED_COMPOSERS, SEED_WORKS
from shared.identification import Observation


def evaluate_track_identification(store: Any) -> dict[str, Any]:
    """Identify every fixture track against ``store`` and score the decisions.

    A decision is a true positive when it names the expected work, a false
    positive when it names another, a false negative when it names none where
    one was expected, and a true negative when it names none where none was.
    """
    identifier = identification.WorkIdentifier(store)
    tp = fp = tn = fn = 0
    movement_ok = movement_total = 0
    details: list[dict[str, Any]] = []
    for tr in FIXTURE_TRACK_ASSIGNMENT_CASES:
        found = identifier.identify(Observation(
            title=tr["title"],
            album_title=tr.get("album_title") or "",
            artists=tuple(a for a in [tr.get("artist_name")] if a),
        ))
        expected = tr["expected_work"]
        predicted = found.work_id
        if expected and predicted == expected:
            tp += 1
        elif predicted and predicted != expected:
            fp += 1
        elif expected:
            fn += 1
        else:
            tn += 1
        if expected and predicted == expected:
            movement_total += 1
            if found.movement == tr["expected_movement"]:
                movement_ok += 1
        details.append({
            "title": tr["title"],
            "expected_work": expected,
            "predicted_work": predicted,
            "status": found.verdict.status,
            "expected_movement": tr["expected_movement"],
            "predicted_movement": found.movement,
            "evidence": found.evidence(),
        })
    return {
        "total": len(FIXTURE_TRACK_ASSIGNMENT_CASES),
        "tp": tp,
        "fp": fp,
        "tn": tn,
        "fn": fn,
        "precision": round(tp / max(tp + fp, 1), 4),
        "recall": round(tp / max(tp + fn, 1), 4),
        "movement_accuracy": round(movement_ok / max(movement_total, 1), 4),
        "details": details,
    }


def run_fixture_eval() -> dict[str, Any]:
    """Run deterministic offline C0 measurements across corpus and ground-truth fixtures."""
    corpus = build_corpus_works()
    genre_counts = Counter(w["corpus_genre"] for w in corpus)
    work_by_id = {w["id"]: w for w in SEED_WORKS}
    comp_by_id = {c["id"]: c for c in SEED_COMPOSERS}

    # 1. Track -> work identification against the whole seeded catalogue.
    with tempfile.TemporaryDirectory(prefix="classic-c0-") as tmp:
        store = catalogue.ClassicCatalogueStore(Path(tmp) / "classic_catalogue.db")
        try:
            track_assignment = evaluate_track_identification(store)
        finally:
            store.close()

    # 2. Release-to-YouTube Music album matching: pairs, and no pair on running time alone
    album_ok = 0
    album_details: list[dict[str, Any]] = []
    with tempfile.TemporaryDirectory(prefix="classic-c0-") as tmp:
        store = catalogue.ClassicCatalogueStore(Path(tmp) / "classic_catalogue.db")
        try:
            identifier = identification.WorkIdentifier(store)
            for case in FIXTURE_ALBUM_MATCH_CASES:
                res = resolver.match_release_to_ytmusic_album(
                    case["release_tracks"],
                    case["yt_album"],
                    work=store.get_work(case["work_id"]),
                    identifier=identifier,
                )
                ok = bool(res["matched"]) == bool(case["expected_matched"]) and (
                    "expected_pairs" not in case or res["paired"] == case["expected_pairs"]
                )
                if ok:
                    album_ok += 1
                album_details.append({
                    "name": case["name"],
                    "expected": case["expected_matched"],
                    "matched": res["matched"],
                    "paired": res["paired"],
                    "reason": res["reason"],
                    "passed": ok,
                })
        finally:
            store.close()

    # 3. Reissue grouping & compilation detection fixture check
    beethoven_5 = work_by_id["work:beethoven-symphony-5"]
    beethoven_comp = comp_by_id[beethoven_5["composer_id"]]
    orig_tracks = [
        {"id": "t1", "title": "Symphony No. 5 in C Minor, Op. 67: I. Allegro con brio", "duration": 439, "isrc": "DEF057401100", "track_position": 1},
        {"id": "t2", "title": "Symphony No. 5 in C Minor, Op. 67: II. Andante con moto", "duration": 594, "isrc": "DEF057401200", "track_position": 2},
        {"id": "t3", "title": "Symphony No. 5 in C Minor, Op. 67: III. Scherzo", "duration": 308, "isrc": "DEF057401300", "track_position": 3},
        {"id": "t4", "title": "Symphony No. 5 in C Minor, Op. 67: IV. Allegro", "duration": 660, "isrc": "DEF057401400", "track_position": 4},
    ]
    with tempfile.TemporaryDirectory(prefix="classic-c0-") as tmp:
        store = catalogue.ClassicCatalogueStore(Path(tmp) / "classic_catalogue.db")
        try:
            identifier = identification.WorkIdentifier(store)
            cand_orig = interpretations._build_release_candidate(  # noqa: SLF001
                {"id": "alb-orig", "title": "Beethoven: Symphonies Nos. 5 & 7", "release_date": "1975-01-01", "label": "DG", "contributors": [{"name": "Carlos Kleiber"}, {"name": "Wiener Philharmoniker"}]},
                orig_tracks,
                beethoven_5,
                beethoven_comp,
                identifier=identifier,
            )
            cand_comp = interpretations._build_release_candidate(  # noqa: SLF001
                {"id": "alb-comp", "title": "Best Classics Ever — 50 Masterpieces", "release_date": "2010-01-01", "nb_tracks": 50, "contributors": [{"name": "Carlos Kleiber"}, {"name": "Wiener Philharmoniker"}]},
                orig_tracks[:1],
                beethoven_5,
                beethoven_comp,
                identifier=identifier,
            )
        finally:
            store.close()
    merged = interpretations.merge_reissues([c for c in (cand_orig, cand_comp) if c], work_id=beethoven_5["id"])

    # 4. Q3 localized + original title coverage across the 50-work corpus
    es_covered = sum(1 for w in corpus if isinstance(w.get("titles"), dict) and "es" in w["titles"])
    orig_covered = sum(1 for w in corpus if w.get("title_original"))

    return {
        "mode": "fixture",
        "timestamp": datetime.now(timezone.utc).isoformat(),
        "corpus_count": len(corpus),
        "genres_covered": {g: genre_counts.get(g, 0) for g in CORPUS_GENRES},
        "all_eight_genres_present": all(genre_counts.get(g, 0) > 0 for g in CORPUS_GENRES),
        "track_assignment": track_assignment,
        "album_matching": {
            "total": len(FIXTURE_ALBUM_MATCH_CASES),
            "passed": album_ok,
            "accuracy": round(album_ok / max(len(FIXTURE_ALBUM_MATCH_CASES), 1), 4),
            "details": album_details,
        },
        "reissue_and_compilation": {
            "merged_recordings": len(merged),
            "compilation_detected": bool(cand_comp and cand_comp["release"]["is_compilation"]),
            "excerpt_detected": bool(cand_comp and cand_comp["release"]["is_excerpt"]),
        },
        "q3_title_coverage": {
            "es_localized": es_covered,
            "original": orig_covered,
            "corpus_size": len(corpus),
        },
    }


def run_live_eval(*, limit: int = 5) -> dict[str, Any]:
    """Run an opt-in paced live probe against MusicBrainz/Deezer over a corpus slice."""
    corpus = build_corpus_works()[:max(1, limit)]
    store = catalogue.get_catalogue_store()
    results: list[dict[str, Any]] = []
    for work in corpus:
        comp = work.get("composer") or {}
        started = time.monotonic()
        interps = interpretations.fetch_work_interpretations(work, comp, catalogue=store, force_refresh=True)
        elapsed = round(time.monotonic() - started, 2)
        results.append({
            "work_id": work["id"],
            "title": work["title"],
            "genre": work["corpus_genre"],
            "recordings": len(interps.get("recordings") or []),
            "albums_examined": interps.get("total_albums_examined", 0),
            "elapsed_sec": elapsed,
        })
        time.sleep(1.2)
    store.close()
    return {
        "mode": "live",
        "timestamp": datetime.now(timezone.utc).isoformat(),
        "sampled_works": len(results),
        "results": results,
    }


def format_markdown_report(summary: dict[str, Any]) -> str:
    """Format a fixture evaluation dict as checked-in Markdown documentation."""
    lines = [
        "# C0 Measurement Corpus Baseline",
        "",
        f"- **Generated:** `{summary['timestamp']}`",
        f"- **Mode:** `{summary['mode']}` (run `PYTHONPATH=. .venv/bin/python scripts/classic_corpus_eval.py --mode fixture`)",
        f"- **Corpus size:** {summary['corpus_count']} works across all 8 required genres (`{summary['all_eight_genres_present']}`)",
        "",
        "## Corpus genre distribution",
        "",
        "| Genre | Works |",
        "| --- | ---: |",
    ]
    for genre, count in summary["genres_covered"].items():
        lines.append(f"| `{genre}` | {count} |")

    ta = summary["track_assignment"]
    am = summary["album_matching"]
    rc = summary["reissue_and_compilation"]
    q3 = summary["q3_title_coverage"]
    lines.extend([
        "",
        "## Metrics",
        "",
        "| Measurement | Result | Notes |",
        "| --- | --- | --- |",
        f"| Track -> work precision | {ta['precision']:.2%} ({ta['tp']}/{ta['tp'] + ta['fp']}) | Tracks named as a work that are that work, against the whole seeded catalogue |",
        f"| Track -> work recall | {ta['recall']:.2%} ({ta['tp']}/{ta['tp'] + ta['fn']}) | Tracks with a work that are named as it; {ta['tn']} tracks correctly left unnamed |",
        f"| Movement index accuracy | {ta['movement_accuracy']:.2%} | Movement of the correctly named tracks |",
        f"| YTM whole-release matching | {am['accuracy']:.2%} ({am['passed']}/{am['total']}) | Each release track paired with the one upload that is it; never on running time alone |",
        f"| Reissue merging | {rc['merged_recordings']} recording from 2 editions | Kleiber DG ISRC overlap merged; compilation/excerpt flagged (`{rc['compilation_detected']}` / `{rc['excerpt_detected']}`) |",
        f"| Q3 title localization coverage | {q3['es_localized']}/{q3['corpus_size']} ES, {q3['original']}/{q3['corpus_size']} original | Fallback chain: app -> English -> original |",
        "",
        "## Album matching ground-truth cases",
        "",
        "| Case | Expected | Matched | Tracks paired | Reason |",
        "| --- | --- | --- | ---: | --- |",
    ])
    for row in am["details"]:
        lines.append(
            f"| {row['name']} | {row['expected']} | {row['matched']} | {row['paired']} | `{row['reason']}` |"
        )
    lines.append("")
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    argp = argparse.ArgumentParser(description="Evaluate Soundsible Classic C0 measurement corpus.")
    argp.add_argument("--mode", choices=("fixture", "live"), default="fixture")
    argp.add_argument("--limit", type=int, default=5, help="Work limit for --mode live.")
    argp.add_argument("--markdown", type=Path, default=None, help="Write Markdown summary report to path.")
    args = argp.parse_args(argv)

    if args.mode == "live":
        report = run_live_eval(limit=args.limit)
        print(json.dumps(report, indent=2, ensure_ascii=False))
        return 0

    report = run_fixture_eval()
    if args.markdown is not None:
        args.markdown.parent.mkdir(parents=True, exist_ok=True)
        args.markdown.write_text(format_markdown_report(report), encoding="utf-8")
    print(json.dumps(report, indent=2, ensure_ascii=False))

    ok = (
        report["corpus_count"] == 50
        and report["all_eight_genres_present"]
        and report["track_assignment"]["precision"] == 1.0
        and report["track_assignment"]["recall"] == 1.0
        and report["album_matching"]["accuracy"] == 1.0
    )
    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
