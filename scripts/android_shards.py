#!/usr/bin/env python3
"""Split the Android emulator suite into shards of equal measured duration.

AndroidJUnitRunner's own `shardIndex`/`numShards` deals test cases out by the
hash of their names. That spreads the case count evenly, not the time: on run
46396015991 one shard ran 10.5 minutes of tests and another 4.6, and the job
lasted as long as the slowest. Here the cases are dealt out by the durations
the shards themselves recorded (`android/ci/emulator-timings.json`), longest
first, each to the shard with the least work so far.

Coverage never depends on that file. Shards 1..N-1 run exactly the units the
plan gives them; shard 0 runs *everything else* — the suite minus what the
other shards list. A test the timings do not know (a new method, a new class)
therefore still runs, on shard 0. A stale timings file only costs balance,
and `verify` checks the shards' JUnit results against the sources after every
run, so a case that ran twice, or not at all, fails the workflow.

TLS scope. Almost every feature test exists twice, `httpX` and `tlsX` (or
`privateHttpX` and `verifiedTlsX`), the same steps against the fixture engine
over HTTP and behind the TLS proxy. Only the transport differs, so on a pull
request the TLS twin runs for the classes that exercise the transport itself
(`TRANSPORT_CLASSES`) and the HTTP twin carries the feature elsewhere. That is
the rule docs/internal/android/HANDOFF.md ("Test pyramid") gives for
development. Every twin still runs, in full scope: the nightly run, release
pull requests, tags, manual runs, and pull requests that change transport code
(see the `android_transport` filter in .github/workflows/ci.yml).
"""

from __future__ import annotations

import argparse
import glob
import json
from pathlib import Path
import re
import statistics
import sys
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
PACKAGE = "com.soundsible.android"
SOURCES = ROOT / "android/app/src/androidTest/java/com/soundsible/android"
TIMINGS = ROOT / "android/ci/emulator-timings.json"

#: Ordered, single-scenario protocols. scripts/android.py drives the offline and
#: Live restarts itself (force-stop between phases) on shard 0, and the release
#: workflow runs the update test; the runner never schedules them.
PROTOCOL_CLASSES = ("LiveRestartTest", "OfflineRestartTest", "ReleaseUpdateTest")

#: Classes whose TLS twin runs on every pull request: they exercise the
#: connection itself (EngineConnection, cookies and certificate trust, sockets,
#: WebRTC relay, streaming and Range reads, in-flight stream closure) rather
#: than a feature that merely travels over it.
TRANSPORT_CLASSES = (
    "ArtworkTest",
    "CarEventsTest",
    "CarExternalTest",
    "ClosureTest",
    "ConnectionTest",
    "DeviceReconnectTest",
    "DeviceSessionTest",
    "DjNetworkTest",
    "LiveHostTest",
    "LiveInputTest",
    "LiveListenerTest",
    "LiveRecoveryTest",
    "LiveRelayTest",
    "LiveResumeTest",
    "LiveUiTest",
    "OfflineTest",
    "PlaybackTest",
    "PodcastTest",
    "PreviewTest",
    "ProgramPcmTest",
    "TransportResetTest",
)

TLS_SCOPES = ("full", "transport")
TLS_TWIN = re.compile(r"^(?:tls|verifiedTls)(?=[A-Z])")
HTTP_TWIN = re.compile(r"^(?:http|privateHttp)(?=[A-Z])")

#: Shard 0 also runs the offline smoke test, the two restart protocols and the
#: startup screenshot (about 75 s on run 46396015991), so it is planned with
#: that much work already on it.
SHARD0_EXTRA_SECONDS = 75.0
#: A class longer than this is dealt out method by method. Shorter classes stay
#: whole, so a method added to one runs on that class's shard.
SPLIT_CLASS_SECONDS = 120.0

_TEST = re.compile(
    r"@Test\b(?:\s*\([^)]*\))?(?:\s*@[\w.]+(?:\([^)]*\))?)*\s*"
    r"(?:(?:public|final|open|override|internal)\s+)*(?:fun|void)\s+`?(\w+)`?\s*\("
)


def suite(sources: Path = SOURCES) -> dict[str, list[str]]:
    """Every instrumented test method in the sources, by class, in file order."""
    found: dict[str, list[str]] = {}
    for path in sorted(sources.iterdir()):
        if path.suffix not in (".java", ".kt"):
            continue
        text = path.read_text(encoding="utf-8")
        methods = _TEST.findall(text)
        annotations = len(re.findall(r"@Test\b", text))
        if len(methods) != annotations:
            raise RuntimeError(f"{path.name}: {annotations} @Test annotations but {len(methods)} test methods parsed")
        if not methods:
            continue
        if not re.search(rf"\bclass\s+{re.escape(path.stem)}\b", text):
            raise RuntimeError(f"{path.name} does not declare class {path.stem}")
        found[path.stem] = methods
    return found


def http_twin(method: str) -> str | None:
    """The HTTP name a TLS twin's feature runs under, or None for other tests."""
    match = TLS_TWIN.match(method)
    return method[match.end():] if match else None


def tls_excluded(tests: dict[str, list[str]], scope: str) -> list[tuple[str, str]]:
    """TLS twins a `transport`-scope run leaves to the full-scope runs."""
    if scope not in TLS_SCOPES:
        raise ValueError(f"TLS scope must be one of {TLS_SCOPES}")
    if scope == "full":
        return []
    excluded = []
    for cls, methods in sorted(tests.items()):
        if cls in TRANSPORT_CLASSES or cls in PROTOCOL_CLASSES:
            continue
        excluded.extend((cls, method) for method in methods if http_twin(method) is not None)
    return excluded


def selected(tests: dict[str, list[str]], scope: str) -> set[tuple[str, str]]:
    """The cases the runner must execute, across all shards, for ``scope``."""
    dropped = set(tls_excluded(tests, scope))
    return {
        (cls, method)
        for cls, methods in tests.items()
        if cls not in PROTOCOL_CLASSES
        for method in methods
        if (cls, method) not in dropped
    }


def load_timings(path: Path = TIMINGS) -> dict[str, float]:
    if not path.exists():
        return {}
    return {name: float(value) for name, value in json.loads(path.read_text())["seconds"].items()}


def plan(count: int, scope: str, *, tests: dict[str, list[str]] | None = None,
         timings: dict[str, float] | None = None) -> list[list[str]]:
    """Units (``Class`` or ``Class#method``) for each shard; shard 0's are implied.

    Deterministic: every shard computes the same plan from the same tree.
    """
    return planned(count, scope, tests=tests, timings=timings)[0]


def planned(count: int, scope: str, *, tests: dict[str, list[str]] | None = None,
            timings: dict[str, float] | None = None) -> tuple[list[list[str]], list[float]]:
    """The plan and the seconds it expects each shard to take."""
    if count < 1:
        raise ValueError("count must be at least 1")
    tests = suite() if tests is None else tests
    timings = load_timings() if timings is None else timings
    run = selected(tests, scope)
    known = sorted(timings.values())
    default = statistics.median(known) if known else 10.0
    units: list[tuple[float, str]] = []
    for cls in sorted(tests):
        methods = [method for method in tests[cls] if (cls, method) in run]
        if not methods:
            continue
        seconds = {method: timings.get(f"{cls}#{method}", default) for method in methods}
        if sum(seconds.values()) > SPLIT_CLASS_SECONDS:
            units.extend((seconds[method], f"{cls}#{method}") for method in methods)
        else:
            units.append((sum(seconds.values()), cls))
    loads = [SHARD0_EXTRA_SECONDS] + [0.0] * (count - 1)
    shards: list[list[str]] = [[] for _ in range(count)]
    for seconds, unit in sorted(units, key=lambda item: (-item[0], item[1])):
        target = min(range(count), key=lambda index: (loads[index], index))
        loads[target] += seconds
        shards[target].append(unit)
    return [sorted(units) for units in shards], loads


def qualified(unit: str) -> str:
    return f"{PACKAGE}.{unit}"


def runner_arguments(index: int, count: int, scope: str, **kwargs) -> dict[str, str]:
    """AndroidJUnitRunner `class`/`notClass` arguments for one shard.

    Shard 0 runs everything the other shards are not given, which is how a test
    missing from the timings still runs exactly once.
    """
    if not 0 <= index < count:
        raise ValueError("shard index out of range")
    tests = kwargs.get("tests") or suite()
    shards = plan(count, scope, **{**kwargs, "tests": tests})
    always = [*PROTOCOL_CLASSES, *(f"{cls}#{method}" for cls, method in tls_excluded(tests, scope))]
    if index == 0:
        others = [unit for shard in shards[1:] for unit in shard]
        return {"notClass": ",".join(qualified(unit) for unit in [*always, *others])}
    if not shards[index]:
        raise RuntimeError(f"Shard {index}/{count} has no tests; use fewer shards")
    return {
        "class": ",".join(qualified(unit) for unit in shards[index]),
        "notClass": ",".join(qualified(unit) for unit in always),
    }


def junit_cases(directory: Path) -> list[tuple[str, str, float]]:
    """(class, method, seconds) of every case in the integration JUnit results below ``directory``."""
    cases = []
    for path in sorted(glob.glob(str(directory / "**/integration-results/**/*.xml"), recursive=True)):
        for case in ET.parse(path).getroot().iter("testcase"):
            cls = case.get("classname", "")
            if not cls.startswith(PACKAGE + "."):
                raise RuntimeError(f"{path}: unexpected test class {cls}")
            cases.append((cls[len(PACKAGE) + 1:], case.get("name", ""), float(case.get("time") or 0)))
    return cases


def verify(directory: Path, scope: str, tests: dict[str, list[str]] | None = None) -> str:
    """Every case the scope requires ran exactly once across the shards' results."""
    tests = suite() if tests is None else tests
    expected = selected(tests, scope)
    ran: dict[tuple[str, str], int] = {}
    for cls, method, _seconds in junit_cases(directory):
        ran[(cls, method)] = ran.get((cls, method), 0) + 1
    missing = sorted(expected - ran.keys())
    unexpected = sorted(ran.keys() - expected)
    repeated = sorted(case for case, times in ran.items() if times > 1)
    if missing or unexpected or repeated:
        def show(cases):
            return ", ".join(f"{cls}#{method}" for cls, method in cases) or "none"
        raise RuntimeError(
            f"The shards did not run the {scope}-scope suite exactly once. "
            f"Missing: {show(missing)}. Not expected: {show(unexpected)}. More than once: {show(repeated)}."
        )
    return f"{len(expected)} cases ran exactly once ({scope} TLS scope)"


def timings_from(directories: list[Path]) -> dict[str, float]:
    """Median duration of each case over the runs whose artifacts are in ``directories``."""
    samples: dict[str, list[float]] = {}
    for directory in directories:
        for cls, method, seconds in junit_cases(directory):
            samples.setdefault(f"{cls}#{method}", []).append(seconds)
    return {name: round(statistics.median(values), 1) for name, values in sorted(samples.items())}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    commands = parser.add_subparsers(dest="command", required=True)
    show = commands.add_parser("plan", help="print each shard's units and planned seconds")
    show.add_argument("--count", type=int, default=8)
    show.add_argument("--tls", choices=TLS_SCOPES, default="transport")
    check = commands.add_parser("verify", help="check downloaded shard results against the sources")
    check.add_argument("results", type=Path)
    check.add_argument("--tls", choices=TLS_SCOPES, required=True)
    refresh = commands.add_parser(
        "timings",
        help="rewrite the timings file from the shard artifacts of one or more runs "
        "(gh run download RUN -p 'soundsible-android-emulator-*' -D DIR)",
    )
    refresh.add_argument("runs", type=Path, nargs="+")
    args = parser.parse_args()
    try:
        if args.command == "plan":
            shards, loads = planned(args.count, args.tls)
            print(f"{len(selected(suite(), args.tls))} cases, {args.tls} TLS scope")
            for index, (units, seconds) in enumerate(zip(shards, loads, strict=True)):
                print(f"shard {index}: {seconds / 60:4.1f} min planned, {len(units)} units")
        elif args.command == "verify":
            print(verify(args.results, args.tls))
        else:
            measured = timings_from(args.runs)
            if not measured:
                raise RuntimeError("No integration JUnit results found")
            TIMINGS.parent.mkdir(parents=True, exist_ok=True)
            TIMINGS.write_text(json.dumps({
                "about": "Median seconds per Android emulator case; written by "
                         "`python scripts/android_shards.py timings`. Only the balance of the "
                         "shards depends on it, never which cases run.",
                "runs": len(args.runs),
                "seconds": measured,
            }, indent=1) + "\n")
            print(f"{len(measured)} cases from {len(args.runs)} runs written to {TIMINGS.relative_to(ROOT)}")
    except (OSError, ValueError, RuntimeError, ET.ParseError) as error:
        print(f"Android shards: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
