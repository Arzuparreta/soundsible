#!/usr/bin/env python3
"""Build the Open Opus snapshot that Soundsible Classic's catalogue starts from.

Open Opus (https://openopus.org, data CC0) curates about 220 composers with
portraits, periods and dates, and about 25,000 works with a genre and
"popular" / "recommended" flags. Its public dump (`/work/dump.json`) carries
no identifiers and no portraits, so this script reads the listing endpoints
instead:

- ``composer/list/name/all.json``: every composer with id, period, dates and portrait;
- ``composer/list/pop.json`` and ``composer/list/rec.json``: the composer flags;
- ``work/list/composer/<id>/genre/all.json``: each composer's works with ids.

The result is written to ``shared/classic/data/openopus.json.gz`` and committed;
`shared/classic/snapshot.py` merges it with the curated layer in
`shared/classic/seed_data.py` when a catalogue database is first created.
Rerun it to refresh the snapshot, then bump ``SNAPSHOT_VERSION`` in
`shared/classic/snapshot.py` so existing stations reseed.

Usage: ``venv/bin/python scripts/build_classic_catalogue.py [--out PATH]``
"""

from __future__ import annotations

import argparse
import datetime as dt
import gzip
import json
import sys
import time
from pathlib import Path
from typing import Any

import requests

HOST = "https://api.openopus.org"
USER_AGENT = "Soundsible-catalogue-builder/1.0 (+https://github.com/Arzuparreta/soundsible)"
ROOT = Path(__file__).resolve().parents[1]
DEFAULT_OUT = ROOT / "shared" / "classic" / "data" / "openopus.json.gz"
REQUEST_GAP_SEC = 0.25


def _get(session: requests.Session, path: str) -> dict[str, Any]:
    for attempt in range(4):
        try:
            resp = session.get(f"{HOST}/{path}", timeout=30)
            resp.raise_for_status()
            payload = resp.json()
            return payload if isinstance(payload, dict) else {}
        except (requests.RequestException, ValueError) as exc:
            if attempt == 3:
                raise
            print(f"  retry {path}: {exc}", file=sys.stderr)
            time.sleep(2 * (attempt + 1))
    return {}


def _year(value: Any) -> int | None:
    text = str(value or "")[:4]
    return int(text) if text.isdigit() else None


def _flag(value: Any) -> bool:
    return str(value) == "1"


def _clean(value: Any) -> str:
    return " ".join(str(value or "").split())


def build(out: Path) -> dict[str, Any]:
    session = requests.Session()
    session.headers["User-Agent"] = USER_AGENT

    listing = _get(session, "composer/list/name/all.json")
    version = str((listing.get("status") or {}).get("version") or "")
    popular_ids = {str(c.get("id")) for c in _get(session, "composer/list/pop.json").get("composers") or []}
    recommended_ids = {str(c.get("id")) for c in _get(session, "composer/list/rec.json").get("composers") or []}

    composers: list[dict[str, Any]] = []
    total_works = 0
    for raw in listing.get("composers") or []:
        cid = str(raw.get("id") or "")
        if not cid:
            continue
        time.sleep(REQUEST_GAP_SEC)
        works_payload = _get(session, f"work/list/composer/{cid}/genre/all.json")
        works: list[dict[str, Any]] = []
        for w in works_payload.get("works") or []:
            title = _clean(w.get("title"))
            if not w.get("id") or not title:
                continue
            item: dict[str, Any] = {"id": str(w["id"]), "title": title, "genre": _clean(w.get("genre"))}
            subtitle = _clean(w.get("subtitle"))
            if subtitle:
                item["subtitle"] = subtitle
            terms = _clean(w.get("searchterms"))
            if terms:
                item["searchterms"] = terms
            if _flag(w.get("popular")):
                item["popular"] = 1
            if _flag(w.get("recommended")):
                item["recommended"] = 1
            works.append(item)
        works.sort(key=lambda item: int(item["id"]))
        total_works += len(works)
        entry: dict[str, Any] = {
            "id": cid,
            "name": _clean(raw.get("name")),
            "complete_name": _clean(raw.get("complete_name")),
            "epoch": _clean(raw.get("epoch")),
            "birth": _year(raw.get("birth")),
            "death": _year(raw.get("death")),
            "portrait": str(raw.get("portrait") or "") or None,
            "works": works,
        }
        if cid in popular_ids:
            entry["popular"] = 1
        if cid in recommended_ids:
            entry["recommended"] = 1
        composers.append(entry)
        print(f"{entry['complete_name']}: {len(works)} works", file=sys.stderr)

    composers.sort(key=lambda item: int(item["id"]))
    snapshot = {
        "source": "Open Opus (api.openopus.org), CC0",
        "api_version": version,
        "fetched": dt.date.today().isoformat(),
        "composers": composers,
    }
    out.parent.mkdir(parents=True, exist_ok=True)
    data = json.dumps(snapshot, ensure_ascii=False, separators=(",", ":"), sort_keys=True).encode("utf-8")
    # mtime=0 keeps the file byte-identical for identical data.
    with out.open("wb") as fh, gzip.GzipFile(fileobj=fh, mode="wb", compresslevel=9, mtime=0) as gz:
        gz.write(data)
    print(f"Wrote {out} ({len(composers)} composers, {total_works} works, {out.stat().st_size} bytes)", file=sys.stderr)
    return snapshot


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--out", type=Path, default=DEFAULT_OUT)
    args = parser.parse_args(argv)
    build(args.out)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
