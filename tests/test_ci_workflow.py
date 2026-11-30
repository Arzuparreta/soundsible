"""The CI plan: what each run must prove, and that nothing is dropped on the way.

scripts/ci.py decides which jobs a run needs and judges the result in `gate`,
the one required check; scripts/android_shards.py deals the emulator suite out
to shards; tests/conftest.py splits pytest in two. Each split must cover every
case exactly once whatever its timing data says, because a stale timings file
may only cost balance, never coverage.
"""

from pathlib import Path
import io
import json
import re
import sys
import zipfile

import pytest
import yaml

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))

import android_shards as shards  # noqa: E402
import ci  # noqa: E402
from conftest import ci_groups  # noqa: E402

WORKFLOW = yaml.safe_load((ROOT / ".github/workflows/ci.yml").read_text())
JOBS = WORKFLOW["jobs"]
NO_CHANGES = {name: False for name in {*ci.FILTERED.values(), "android_transport"}}


# --- scope -----------------------------------------------------------------

@pytest.mark.parametrize("event,ref,head_ref,mode", [
    ("pull_request", "refs/pull/7/merge", "fix/thing", "pr"),
    ("pull_request", "refs/pull/8/merge", "release/v0.45.0", "full"),
    ("push", "refs/heads/main", "", "publish"),
    ("push", "refs/tags/v0.45.0", "", "full"),
    ("workflow_dispatch", "refs/tags/v0.45.0", "", "full"),
    ("workflow_dispatch", "refs/heads/ci/rework", "", "full"),
    ("schedule", "refs/heads/main", "", "full"),
])
def test_each_event_gets_its_mode(event, ref, head_ref, mode):
    assert ci.mode_for(event, ref, head_ref) == mode


def test_a_pull_request_runs_what_its_paths_need():
    decided = ci.scope("pull_request", "refs/pull/7/merge", "fix", {**NO_CHANGES, "ui": True})
    assert decided["mode"] == "pr"
    assert {job for job, needed in decided["run"].items() if needed} == {"static", "tests", "coverage",
                                                                          "ui_build", "browser"}
    assert decided["android_tls"] == "transport"


def test_transport_code_runs_every_tls_twin_on_a_pull_request():
    decided = ci.scope("pull_request", "refs/pull/7/merge", "fix",
                       {**NO_CHANGES, "android": True, "android_transport": True})
    assert decided["run"]["android"] and decided["android_tls"] == "full"


def test_full_scope_runs_everything_with_every_tls_twin():
    decided = ci.scope("schedule", "refs/heads/main", "", NO_CHANGES)
    assert all(decided["run"].values()) and decided["android_tls"] == "full"


def test_a_tag_leaves_installers_and_ipa_to_the_release_workflow():
    decided = ci.scope("workflow_dispatch", "refs/tags/v0.45.0", "", NO_CHANGES)
    assert {job for job, needed in decided["run"].items() if not needed} == {"desktop", "ios"}


@pytest.mark.parametrize("android", [False, True])
def test_a_main_push_tests_nothing_and_only_seeds_the_gradle_cache(android):
    decided = ci.scope("push", "refs/heads/main", "", {**NO_CHANGES, "android": android})
    assert {job for job, needed in decided["run"].items() if needed} == ({"android"} if android else set())


# --- the workflow reads the same decisions ----------------------------------

def test_every_decided_job_reads_the_run_map_and_is_judged_by_the_gate():
    gate = JOBS["gate"]
    assert set(gate["needs"]) == {"changes", *ci.JOBS}
    assert gate["if"] == "always() && needs.changes.outputs.mode != 'publish'"
    for job in ci.JOBS:
        assert JOBS[job]["if"] == f"fromJSON(needs.changes.outputs.run).{job}", job
    # Every job of the workflow is either decided by the run map, or one of
    # the few that are not tests: the decision itself, the gate, publishing.
    assert set(JOBS) == {"changes", "gate", "publish", "attest_image", *ci.JOBS}


def test_every_filter_the_plan_reads_exists():
    step = next(step for step in JOBS["changes"]["steps"] if step.get("id") == "filter")
    filters = yaml.safe_load(step["with"]["filters"])
    assert {*ci.FILTERED.values(), "android_transport"} <= set(filters)


def test_the_called_workflows_cannot_cancel_each_other():
    # CI and Release both call these on a tag; a concurrency group in the
    # called workflow would be shared and cancel one of the two runs.
    for name in ("android-build.yml", "desktop-build.yml", "ios-build.yml"):
        workflow = yaml.safe_load((ROOT / ".github/workflows" / name).read_text())
        assert "concurrency" not in workflow, name
        assert set(workflow[True]) == {"workflow_call", "workflow_dispatch"}, name


def test_the_release_waits_for_the_ci_gate_not_for_check_names():
    import android_release

    assert android_release.GATE == "gate" and android_release.CI_WORKFLOW == "ci.yml"
    assert JOBS["publish"]["needs"] == ["changes", "gate"]


# --- gate ------------------------------------------------------------------

def _needs(**results):
    return {"changes": {"result": "success"}, **{job: {"result": result} for job, result in results.items()}}


def _all(result, **overrides):
    return _needs(**({job: result for job in ci.JOBS} | overrides))


def test_gate_passes_when_needed_jobs_succeed_and_the_rest_skip():
    run = ci.scope("pull_request", "refs/pull/7/merge", "fix", {**NO_CHANGES, "ui": True})["run"]
    needs = _all("skipped", static="success", tests="success", coverage="success", ui_build="success",
                 browser="success")
    assert ci.gate(needs, run, "pr") == []


@pytest.mark.parametrize("result", ["skipped", "failure", "cancelled"])
def test_gate_fails_when_a_needed_job_did_not_succeed(result):
    run = ci.scope("schedule", "refs/heads/main", "", NO_CHANGES)["run"]
    problems = ci.gate(_all("success", android=result), run, "full")
    assert problems == [f"android: {result}, but this run needed it"]


@pytest.mark.parametrize("result", ["failure", "cancelled"])
def test_gate_fails_when_an_unneeded_job_ran_and_failed(result):
    run = ci.scope("pull_request", "refs/pull/7/merge", "fix", NO_CHANGES)["run"]
    needs = _all("skipped", static="success", tests="success", coverage="success", docker=result)
    assert ci.gate(needs, run, "pr") == [f"docker: {result}"]


def test_gate_fails_without_a_decision():
    assert ci.gate({"changes": {"result": "failure"}}, {}, "") == ["unknown mode ''", "changes: failure"]


def test_gate_accepts_a_reused_proof_with_every_suite_skipped():
    assert ci.gate(_all("skipped"), {job: False for job in ci.JOBS}, "reused") == []


# --- proof ------------------------------------------------------------------

TAG, HEAD, TREE = "t" * 40, "h" * 40, "e" * 40


def _api(pulls, runs, jobs):
    def api(_, path):
        if path.endswith(f"/commits/{TAG}/pulls"):
            return pulls
        if "/actions/workflows/ci.yml/runs?" in path:
            assert f"head_sha={HEAD}" in path and "event=pull_request" in path
            return {"workflow_runs": runs}
        run_id = int(re.search(r"/runs/(\d+)/jobs", path)[1])
        return {"jobs": jobs[run_id]}
    return api


MERGED = [{"merged_at": "2026-11-30T12:00:00Z", "merge_commit_sha": TAG, "head": {"sha": HEAD}}]
GREEN_GATE = [{"name": "gate", "conclusion": "success"}]


def _find(pulls=MERGED, runs=None, jobs=None, proofs=None):
    runs = runs if runs is not None else [{"id": 5, "conclusion": "success", "html_url": "https://run/5"}]
    jobs = jobs if jobs is not None else {5: GREEN_GATE}
    proofs = proofs if proofs is not None else {5: {"tree": TREE, "mode": "full"}}
    return ci.find_proof(TAG, TREE, "o/r", api=_api(pulls, runs, jobs), proof_of=lambda run, repo: proofs.get(run))


def test_a_tag_reuses_the_full_scope_proof_of_its_own_tree():
    assert _find() == "https://run/5"


@pytest.mark.parametrize("change", [
    {"proofs": {5: {"tree": "f" * 40, "mode": "full"}}},  # another tree: base moved after the run
    {"proofs": {5: {"tree": TREE, "mode": "pr"}}},        # a pull-request-scope proof
    {"proofs": {}},                                        # no proof uploaded
    {"jobs": {5: [{"name": "gate", "conclusion": "failure"}]}},
    {"runs": [{"id": 5, "conclusion": "failure", "html_url": "https://run/5"}]},
    {"pulls": [{**MERGED[0], "merge_commit_sha": "x" * 40}]},  # the PR was not merged as this commit
    {"pulls": [{**MERGED[0], "merged_at": None}]},
    {"pulls": []},
])
def test_a_tag_without_an_exact_full_scope_proof_runs_everything(change):
    assert _find(**change) is None


def test_the_newest_matching_run_is_the_proof():
    runs = [{"id": 5, "conclusion": "success", "html_url": "https://run/5"},
            {"id": 9, "conclusion": "success", "html_url": "https://run/9"}]
    proofs = {5: {"tree": TREE, "mode": "full"}, 9: {"tree": TREE, "mode": "full"}}
    assert _find(runs=runs, jobs={5: GREEN_GATE, 9: GREEN_GATE}, proofs=proofs) == "https://run/9"


def test_the_proof_artifact_is_read_from_its_zip(monkeypatch):
    archive = io.BytesIO()
    with zipfile.ZipFile(archive, "w") as bundle:
        bundle.writestr("proof.json", json.dumps({"tree": TREE, "mode": "full"}))
    answers = {
        "repos/o/r/actions/runs/5/artifacts?name=ci-proof": json.dumps({"artifacts": [{"id": 3, "expired": False}]}),
        "repos/o/r/actions/artifacts/3/zip": archive.getvalue(),
    }
    monkeypatch.setattr(ci, "gh", lambda *args: answers[args[-1]] if isinstance(answers[args[-1]], bytes)
                        else answers[args[-1]].encode())
    assert ci.read_proof(5, "o/r") == {"tree": TREE, "mode": "full"}


# --- pytest groups ------------------------------------------------------------

def test_every_test_file_is_in_exactly_one_group():
    durations = json.loads((ROOT / "tests/ci_durations.json").read_text())["seconds"]
    files = {path.relative_to(ROOT).as_posix() for path in (ROOT / "tests").glob("test_*.py")}
    files.add("tests/test_not_timed_yet.py")
    groups = ci_groups(files, 2, durations)
    assert set(groups) == files and set(groups.values()) == {1, 2}
    loads = [sum(durations.get(name, 0) for name, group in groups.items() if group == index) for index in (1, 2)]
    assert max(loads) - min(loads) < 0.2 * sum(loads)


def test_durations_are_read_from_pytest_logs():
    log = ("2026-11-30T10:06:05.2007401Z 49.71s call     tests/test_a.py::test_x[1]\n"
           "1.50s setup    tests/test_a.py::test_y\n"
           "0.75s call     tests/test_b.py::test_z\n")
    assert ci.durations([log]) == {"tests/test_a.py": 51.21, "tests/test_b.py": 0.75}


# --- Android shards -----------------------------------------------------------

SUITE = shards.suite()


def test_the_parser_finds_every_instrumented_test():
    for path in sorted(shards.SOURCES.iterdir()):
        text = path.read_text()
        count = len(re.findall(r"@Test\b", text))
        assert len(SUITE.get(path.stem, [])) == count, path.name


def test_every_tls_twin_left_to_full_scope_has_its_http_twin():
    for cls, method in shards.tls_excluded(SUITE, "transport"):
        feature = shards.http_twin(method)
        assert any(shards.HTTP_TWIN.match(other) and other[shards.HTTP_TWIN.match(other).end():] == feature
                   for other in SUITE[cls]), f"{cls}#{method} has no HTTP twin"


def test_every_transport_class_exists_and_keeps_a_tls_twin():
    for cls in shards.TRANSPORT_CLASSES:
        assert any(shards.TLS_TWIN.match(method) for method in SUITE[cls]), cls


def test_protocol_classes_are_never_scheduled():
    for scope in shards.TLS_SCOPES:
        assert not {cls for cls, _ in shards.selected(SUITE, scope)} & set(shards.PROTOCOL_CLASSES)


def _units(arguments):
    return [unit.removeprefix(shards.PACKAGE + ".") for unit in arguments.split(",") if unit]


def _shard_cases(tests, count, scope, timings, device=None):
    """Simulate AndroidJUnitRunner's `class`/`notClass` filters on each shard.

    ``device`` is the suite the APK really contains, which is ``tests`` unless
    a test is missing from what the plan was computed from."""
    ran = []
    for index in range(count):
        arguments = shards.runner_arguments(index, count, scope, tests=tests, timings=timings)
        include, exclude = _units(arguments.get("class", "")), set(_units(arguments["notClass"]))
        for cls, methods in (device or tests).items():
            for method in methods:
                listed = not include or cls in include or f"{cls}#{method}" in include
                if listed and cls not in exclude and f"{cls}#{method}" not in exclude:
                    ran.append((index, cls, method))
    return ran


@pytest.mark.parametrize("scope", shards.TLS_SCOPES)
def test_the_shards_run_the_scope_exactly_once(scope):
    ran = _shard_cases(SUITE, 8, scope, shards.load_timings())
    cases = [(cls, method) for _, cls, method in ran]
    assert len(cases) == len(set(cases))
    assert set(cases) == shards.selected(SUITE, scope)


def test_a_test_without_timings_is_planned_and_runs_once():
    tests = {**SUITE, "BrandNewTest": ["httpBrandNew", "tlsBrandNew"],
             "ProgramMixOutputTest": [*SUITE["ProgramMixOutputTest"], "httpAddedLater"]}
    ran = _shard_cases(tests, 8, "transport", shards.load_timings())
    assert sorted((cls, method) for _, cls, method in ran) == sorted(shards.selected(tests, "transport"))


def test_a_test_the_plan_never_saw_runs_on_shard_zero():
    # Shard 0 is "everything the other shards are not given", so even a test
    # the plan missed (in a class of its own, or in a class split by method)
    # runs exactly once; `verify` then reports it as unexpected.
    device = {**SUITE, "UnparsedTest": ["httpUnparsed"],
              "ProgramMixOutputTest": [*SUITE["ProgramMixOutputTest"], "httpUnparsed"]}
    ran = _shard_cases(SUITE, 8, "transport", shards.load_timings(), device=device)
    assert [(index, cls, method) for index, cls, method in ran if method == "httpUnparsed"] == [
        (0, "ProgramMixOutputTest", "httpUnparsed"), (0, "UnparsedTest", "httpUnparsed")]


def test_stale_timings_only_cost_balance():
    stale = {"GoneTest#httpGone": 900.0, **{key: 1.0 for key in shards.load_timings()}}
    cases = [(cls, method) for _, cls, method in _shard_cases(SUITE, 8, "full", stale)]
    assert sorted(cases) == sorted(shards.selected(SUITE, "full"))


def test_the_measured_plan_is_balanced():
    planned, loads = shards.planned(8, "transport")
    assert max(loads) - min(loads) < 60
    planned, loads = shards.planned(8, "full")
    assert max(loads) - min(loads) < 60


def _junit(directory, shard, cases):
    target = directory / f"soundsible-android-emulator-{shard}-sha" / "build/integration-results/connected/debug"
    target.mkdir(parents=True)
    body = "".join(f'<testcase classname="{shards.PACKAGE}.{cls}" name="{method}" time="1.0"/>' for cls, method in cases)
    (target / "TEST-shard.xml").write_text(f'<testsuite tests="{len(cases)}">{body}</testsuite>')


def test_verify_accepts_exactly_the_scope(tmp_path):
    tests = {"ATest": ["httpA", "tlsA"], "ConnectionTest": ["httpC", "tlsC"]}
    _junit(tmp_path, 0, [("ATest", "httpA"), ("ConnectionTest", "tlsC")])
    _junit(tmp_path, 1, [("ConnectionTest", "httpC")])
    assert shards.verify(tmp_path, "transport", tests) == "3 cases ran exactly once (transport TLS scope)"
    with pytest.raises(RuntimeError, match="Missing: ATest#tlsA"):
        shards.verify(tmp_path, "full", tests)


@pytest.mark.parametrize("extra,message", [
    ([("ATest", "httpA")], "More than once: ATest#httpA"),
    ([("ATest", "tlsA")], "Not expected: ATest#tlsA"),
])
def test_verify_refuses_a_case_run_twice_or_out_of_scope(tmp_path, extra, message):
    tests = {"ATest": ["httpA", "tlsA"], "ConnectionTest": ["httpC", "tlsC"]}
    _junit(tmp_path, 0, [("ATest", "httpA"), ("ConnectionTest", "tlsC"), ("ConnectionTest", "httpC")])
    _junit(tmp_path, 1, extra)
    with pytest.raises(RuntimeError, match=message):
        shards.verify(tmp_path, "transport", tests)
