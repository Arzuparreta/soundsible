#!/usr/bin/env python3
"""Time what a listener waits for, on engines of your own, against real providers.

Start one engine per source tree, each with its own state directory, on the disk
you want to know about. Never point it at a station somebody uses:

    python scripts/benchmark_station.py serve --state /slow/disk/new --port 5192
    python scripts/benchmark_station.py serve --state /slow/disk/old --port 5191 --source /path/to/old/tree

Then ask both the same things, taking turns, so the network and the disk treat
them alike:

    python scripts/benchmark_station.py measure --engine old=5191:/slow/disk/old --engine new=5192:/slow/disk/new \\
        previews -- VIDEO_ID...   # ids neither has played: a cold start each
    ... search "words" "more words"
    ... covers -- VIDEO_ID...

`serve` also samples the loop from a native thread and writes every pause above
50 ms to `stalls.jsonl`, with what the engine was doing; `measure` sums them up.
Results of record: docs/internal/performance/fast-resolution.md.
"""

from __future__ import annotations

import argparse
import json
import os
import statistics
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from urllib.parse import quote

STALL_SEC = 0.05
#: What a browser needs before it can start: the header and the first fragment.
FIRST_BYTES = 64 * 1024
#: The engine sends audio as it arrives to clients known to read fragments.
BROWSER = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36"


def serve(args) -> int:
    source, state = args.source.resolve(), args.state.resolve()
    for name in ("config", "data", "cache", "logs", "music"):
        (state / name).mkdir(parents=True, exist_ok=True)
    os.environ.update(
        SOUNDSIBLE_CONFIG_DIR=str(state / "config"), SOUNDSIBLE_DATA_DIR=str(state / "data"),
        SOUNDSIBLE_CACHE_DIR=str(state / "cache"), SOUNDSIBLE_LOG_DIR=str(state / "logs"),
        SOUNDSIBLE_MUSIC_DIR=str(state / "music"), SOUNDSIBLE_HOST="127.0.0.1", SOUNDSIBLE_PORT=str(args.port),
        SOUNDSIBLE_SKIP_UI_BUILD="1", YTDLP_AUTO_UPDATE="false", CURL_CFFI_AUTO_UPDATE="false",
    )
    sys.path.insert(0, str(source))
    os.chdir(source)
    from shared.cooperative import patch_process

    patch_process()
    _sample_loop(source, state / "stalls.jsonl")
    from shared.container_entrypoint import main

    return main()


def _sample_loop(source: Path, log: Path) -> None:
    import traceback

    import gevent
    from gevent import monkey

    sleep = monkey.get_original("time", "sleep")
    loop = monkey.get_original("_thread", "get_ident")()
    beat = [time.perf_counter()]

    def tick() -> None:
        while True:
            gevent.sleep(0.005)
            beat[0] = time.perf_counter()

    def watch() -> None:
        started, stack = 0.0, None
        with log.open("a", buffering=1) as out:
            while True:
                sleep(0.01)
                if time.perf_counter() - beat[0] > STALL_SEC:
                    if stack is None:
                        started = beat[0]
                        frames = traceback.extract_stack(sys._current_frames().get(loop))
                        stack = [f"{os.path.relpath(f.filename, source)}:{f.lineno}:{f.name}" for f in frames][-14:]
                elif stack is not None:
                    out.write(json.dumps({"at": time.time(), "ms": round((beat[0] - started) * 1000), "stack": stack}) + "\n")
                    stack = None

    gevent.spawn(tick)
    monkey.get_original("_thread", "start_new_thread")(watch, ())


def _get(port: int, path: str, first: int = 1) -> tuple[int, float, float]:
    """Status, seconds to the first `first` bytes, seconds to the last one."""
    import requests

    started, size, reached = time.perf_counter(), 0, None
    with requests.get(f"http://127.0.0.1:{port}{path}", headers={"User-Agent": BROWSER}, stream=True, timeout=60) as response:
        for chunk in response.iter_content(16384):
            size += len(chunk)
            if reached is None and size >= first:
                reached = time.perf_counter() - started
        whole = time.perf_counter() - started
        return response.status_code, reached if reached is not None else whole, whole


def _report(what: str, name: str, seconds: list[float]) -> None:
    ordered = sorted(seconds)
    if not ordered:
        print(f"{what:26} {name:8} no answer")
        return
    p95 = ordered[min(len(ordered) - 1, round(0.95 * (len(ordered) - 1)))]
    print(f"{what:26} {name:8} n={len(ordered):<3} median {statistics.median(ordered) * 1000:7.0f} ms   "
          f"p95 {p95 * 1000:7.0f}   max {ordered[-1] * 1000:7.0f}")


def measure(args) -> int:
    engines = {}
    for given in args.engine:
        name, _, rest = given.partition("=")
        port, _, state = rest.partition(":")
        engines[name] = int(port), Path(state)
    began = time.time()

    def in_turn(path_for, first: int = 1):
        firsts, wholes = {name: [] for name in engines}, {name: [] for name in engines}
        try:
            for index, value in enumerate(args.values):
                for name in sorted(engines, reverse=bool(index % 2)):
                    status, reached, whole = _get(engines[name][0], path_for(value), first)
                    if status not in (200, 206):
                        print(f"{name}: {status} for {value}", flush=True)
                        continue
                    firsts[name].append(reached)
                    wholes[name].append(whole)
        except KeyboardInterrupt:
            print("interrupted; what was measured until then:")
        return firsts, wholes

    if args.what == "previews":
        firsts, wholes = in_turn(lambda video: f"/api/preview/stream/{video}", FIRST_BYTES)
        for name in engines:
            _report("song, first 64 KiB", name, firsts[name])
        for name in engines:
            _report("song, complete", name, wholes[name])
    elif args.what == "search":
        for label, stage in (("search, first time", ""), ("search, repeated", ""), ("search, quick stage", "&stage=quick")):
            _, wholes = in_turn(lambda words: f"/api/v1/pages/search?q={quote(words)}{stage}")
            for name in engines:
                _report(label, name, wholes[name])
    else:
        for name in engines:
            started = time.perf_counter()
            with ThreadPoolExecutor(6) as browser:
                times = list(browser.map(lambda video: _get(engines[name][0], f"/api/preview/cover/{video}")[2], args.values))
            _report("cover, six at once", name, times)
            print(f"{'':26} {name:8} all {len(times)} in {(time.perf_counter() - started) * 1000:.0f} ms")
    for name, (_, state) in engines.items():
        log = state / "stalls.jsonl"
        rows = [json.loads(line) for line in log.read_text().splitlines()] if log.is_file() else []
        pauses = sorted((row["ms"] for row in rows if row["at"] >= began), reverse=True)
        print(f"loop paused > {STALL_SEC * 1000:.0f} ms       {name:8} {len(pauses)} times, {sum(pauses)} ms in all, longest {pauses[:5]}")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(required=True)
    server = commands.add_parser("serve", help="run an isolated engine that records its loop's pauses")
    server.add_argument("--state", type=Path, required=True, help="its own directory; created when missing")
    server.add_argument("--port", type=int, required=True)
    server.add_argument("--source", type=Path, default=Path(__file__).resolve().parent.parent, help="the tree to run")
    server.set_defaults(run=serve)
    client = commands.add_parser("measure", help="time the same requests on each engine, in turn")
    client.add_argument("--engine", action="append", required=True, metavar="NAME=PORT:STATE")
    client.add_argument("what", choices=("previews", "search", "covers"))
    client.add_argument("values", nargs="+", help="video ids, or searches")
    client.set_defaults(run=measure)
    args = parser.parse_args()
    return args.run(args)


if __name__ == "__main__":
    raise SystemExit(main())
