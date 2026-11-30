#!/usr/bin/env python3
"""What one CI run must prove, and whether it did. Used by .github/workflows/ci.yml.

`scope` decides, once per run, which jobs run (the `run` map every job's `if`
reads) and how much each proves:

- ``pr``: a pull request. Each primitive is proven once, at the cheapest level
  that proves it, and only when the pull request changes a path it reads.
- ``full``: the nightly run, manual runs, release pull requests (``release/v*``)
  and tags. Everything, every Android TLS twin, both Windows architectures.
- ``publish``: a push to main. The ruleset only lets a commit onto main through
  a pull request that is up to date with main, so the pushed tree is the tree
  that pull request's run tested. Nothing is tested again; the image is
  published and the Gradle cache seeded.
- ``reused``: a tag whose tree a full-scope pull-request run already proved
  (`proof`). The tag publishes without running the suites a second time.

`gate` is the one required check. Every job the `run` map selected must have
succeeded, every other job must have been skipped, and only then does it upload
the run's proof: the tree it tested and the scope it tested it at.

`timings-in` and `timings-out` keep what the Android shards and the pytest
halves are balanced by: each nightly run on main adds its own measurements,
and every run reads the medians once, in `changes`, so all its shards and
halves plan from the same numbers.

`proof` looks for such a proof on a tag: the pull request that produced the
tagged commit, a successful CI run on its head, and a full-scope proof whose
tree is the tag's tree.
"""

from __future__ import annotations

import argparse
import io
import json
import os
from pathlib import Path
import statistics
import subprocess
import sys
import zipfile

#: Jobs ci.yml can run, besides `changes` and `gate` themselves. A pull request
#: runs a job when one of its paths changed (`changes` filters of the same
#: name); `static`, `tests` and `coverage` read the whole tree and always run.
FILTERED = {
    "ui_build": "ui",
    "browser": "ui",
    "docker": "docker",
    "docker_arm64": "docker",
    "community_docker": "community",
    "android": "android",
    "desktop": "desktop",
    "desktop_shell": "desktop_shell",
    "ios": "ios",
}
ALWAYS = ("static", "tests", "coverage")
JOBS = (*ALWAYS, *FILTERED)
MODES = ("pr", "full", "publish", "reused")
PROOF_ARTIFACT = "ci-proof"


def mode_for(event: str, ref: str, head_ref: str = "") -> str:
    if event == "pull_request":
        return "full" if head_ref.startswith("release/v") else "pr"
    if event == "push" and ref == "refs/heads/main":
        return "publish"
    # schedule, workflow_dispatch, and tags (push or dispatched by release-tag.yml).
    return "full"


def scope(event: str, ref: str, head_ref: str, filters: dict[str, bool]) -> dict:
    mode = mode_for(event, ref, head_ref)
    if mode == "pr":
        run = {job: True for job in ALWAYS} | {job: filters[name] for job, name in FILTERED.items()}
    elif mode == "full":
        run = {job: True for job in JOBS}
        if ref.startswith("refs/tags/"):
            # release.yml builds, smoke-tests and publishes these on the tag.
            run["desktop"] = run["ios"] = False
    else:
        run = {job: False for job in JOBS}
        # A main push seeds the Gradle cache when Android's inputs changed:
        # only main's caches are shared with every pull request.
        run["android"] = mode == "publish" and filters["android"]
    android_tls = "full" if mode == "full" or filters.get("android_transport") else "transport"
    return {"mode": mode, "run": run, "android_tls": android_tls}


def gate(needs: dict, run: dict[str, bool], mode: str) -> list[str]:
    """Problems with a run's results; empty when the run proved what it had to."""
    problems = []
    if mode not in MODES:
        problems.append(f"unknown mode {mode!r}")
    if needs.get("changes", {}).get("result") != "success":
        return problems + [f"changes: {needs.get('changes', {}).get('result', 'missing')}"]
    if set(run) != set(JOBS):
        problems.append(f"run map does not list exactly the jobs {sorted(JOBS)}")
    for job in sorted(set(needs) - {"changes"}):
        result = needs[job].get("result")
        if job not in run:
            problems.append(f"{job}: not in the run map")
        elif run[job] and result != "success":
            problems.append(f"{job}: {result}, but this run needed it")
        elif not run[job] and result not in ("skipped", "success"):
            problems.append(f"{job}: {result}")
    for job in sorted(set(run) - set(needs)):
        problems.append(f"{job}: not a dependency of the gate")
    return problems


def gh(*args: str) -> bytes:
    return subprocess.run(["gh", *args], check=True, capture_output=True).stdout


def gh_json(*args: str):
    return json.loads(gh(*args))


def read_proof(run_id: int, repo: str) -> dict | None:
    listing = gh_json("api", f"repos/{repo}/actions/runs/{run_id}/artifacts?name={PROOF_ARTIFACT}")
    artifacts = [item for item in listing.get("artifacts", []) if not item.get("expired")]
    if not artifacts:
        return None
    archive = gh("api", f"repos/{repo}/actions/artifacts/{artifacts[0]['id']}/zip")
    with zipfile.ZipFile(io.BytesIO(archive)) as bundle:
        return json.loads(bundle.read("proof.json"))


def find_proof(sha: str, tree: str, repo: str, *, api=gh_json, proof_of=read_proof) -> str | None:
    """URL of a successful full-scope pull-request run that tested ``tree``, if any.

    The candidates are the runs on the head of the pull request that was merged
    as ``sha``. A run counts only if it succeeded, its `gate` job succeeded and
    the proof that gate uploaded names this exact tree at full scope.
    """
    for pull in api("api", f"repos/{repo}/commits/{sha}/pulls"):
        if not pull.get("merged_at") or pull.get("merge_commit_sha") != sha:
            continue
        head = pull["head"]["sha"]
        runs = api("api", f"repos/{repo}/actions/workflows/ci.yml/runs?head_sha={head}&event=pull_request&per_page=30")
        for candidate in sorted(runs.get("workflow_runs", []), key=lambda item: -item["id"]):
            if candidate.get("conclusion") != "success":
                continue
            jobs = api("api", f"repos/{repo}/actions/runs/{candidate['id']}/jobs?per_page=100")["jobs"]
            if not any(job["name"] == "gate" and job.get("conclusion") == "success" for job in jobs):
                continue
            proof = proof_of(candidate["id"], repo)
            if proof and proof.get("tree") == tree and proof.get("mode") == "full":
                return candidate["html_url"]
    return None


#: How many nightly measurements each duration's median is taken over.
TIMING_SAMPLES = 5


def record_timings(history: dict, android: dict[str, float], pytest: dict[str, float],
                   keep: int = TIMING_SAMPLES) -> dict:
    """``history`` with one more full-scope measurement of each case and test file.

    Only what the newest run measured stays: a removed test leaves with it,
    and a new one starts with a single sample."""
    updated = {}
    for kind, measured in (("android", android), ("pytest", pytest)):
        previous = history.get(kind, {})
        updated[kind] = {name: [*previous.get(name, []), round(seconds, 2)][-keep:]
                         for name, seconds in sorted(measured.items())}
    return updated


def median_timings(history: dict) -> dict[str, dict[str, float]]:
    return {kind: {name: round(statistics.median(samples), 2) for name, samples in history.get(kind, {}).items()}
            for kind in ("android", "pytest")}


def write_outputs(values: dict[str, str]) -> None:
    target = os.getenv("GITHUB_OUTPUT")
    lines = "".join(f"{key}={value}\n" for key, value in values.items())
    if target:
        with open(target, "a", encoding="utf-8") as output:
            output.write(lines)
    print(lines, end="")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("scope", help="FILTERS (paths-filter outputs as JSON) → mode, run map, Android TLS scope")
    commands.add_parser("gate", help="NEEDS, RUN, MODE → fail unless the run proved what it had to")
    commands.add_parser("proof", help="on a tag: TREE → mode=reused when a pull request already proved it")
    record = commands.add_parser("timings-in", help="add a nightly run's measured durations to the history file")
    record.add_argument("--history", type=Path, required=True)
    record.add_argument("--android", type=Path, required=True, help="the run's downloaded emulator shard artifacts")
    record.add_argument("--pytest", type=Path, required=True, help="the run's --ci-durations-out files")
    measured = commands.add_parser("timings-out", help="the medians of the history file, as job outputs")
    measured.add_argument("--history", type=Path, required=True)
    args = parser.parse_args()
    env = os.environ
    if args.command == "timings-in":
        import android_shards

        history = json.loads(args.history.read_text()) if args.history.exists() else {}
        android = {f"{cls}#{method}": seconds for cls, method, seconds in android_shards.junit_cases(args.android)}
        pytest = {}
        for path in sorted(args.pytest.glob("**/*.json")):
            pytest.update(json.loads(path.read_text()))
        if not android or not pytest:
            print(f"No measurement to record (Android cases: {len(android)}, test files: {len(pytest)})", file=sys.stderr)
            return 1
        args.history.parent.mkdir(parents=True, exist_ok=True)
        args.history.write_text(json.dumps(record_timings(history, android, pytest), indent=1) + "\n")
        print(f"Recorded {len(android)} Android cases and {len(pytest)} test files")
        return 0
    if args.command == "timings-out":
        if not args.history.exists():
            print("No measured durations yet; the seed files decide.")
            write_outputs({"android": "", "pytest": ""})
            return 0
        medians = median_timings(json.loads(args.history.read_text()))
        write_outputs({kind: json.dumps(values, separators=(",", ":")) for kind, values in medians.items()})
        return 0
    if args.command == "scope":
        filters = {name: value == "true" for name, value in json.loads(env["FILTERS"]).items()}
        decided = scope(env["GITHUB_EVENT_NAME"], env["GITHUB_REF"], env.get("GITHUB_HEAD_REF", ""), filters)
        write_outputs({"mode": decided["mode"], "run": json.dumps(decided["run"], separators=(",", ":")),
                       "android_tls": decided["android_tls"]})
        return 0
    if args.command == "gate":
        problems = gate(json.loads(env["NEEDS"]), json.loads(env["RUN"] or "{}"), env["MODE"])
        for problem in problems:
            print(f"::error::{problem}")
        if problems:
            return 1
        print(f"Every job this {env['MODE']} run needed succeeded.")
        Path("proof.json").write_text(json.dumps({
            "tree": env["TREE"], "mode": env["MODE"], "sha": env["GITHUB_SHA"],
            "event": env["GITHUB_EVENT_NAME"], "run_id": env["GITHUB_RUN_ID"],
        }, indent=2) + "\n")
        return 0
    try:
        url = find_proof(env["GITHUB_SHA"], env["TREE"], env["GITHUB_REPOSITORY"])
    except (subprocess.CalledProcessError, KeyError, ValueError, zipfile.BadZipFile) as error:
        # No proof is not a failure: the tag then runs the full scope itself.
        print(f"::warning::Could not look up a proof for this tree ({error}); running the full scope.")
        url = None
    if url:
        print(f"::notice::{url} already proved this tree at full scope; not testing it again.")
        write_outputs({"mode": "reused", "run": json.dumps({job: False for job in JOBS}, separators=(",", ":")),
                       "proof": url})
    else:
        print("No full-scope pull-request run proved this tree; the tag runs the full scope.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
