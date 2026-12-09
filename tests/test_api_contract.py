"""The API contract: its generated client types, its validator and its examples."""

import json
import re
from pathlib import Path

import pytest
from flask import Blueprint, Flask, Response
from flask.testing import EnvironBuilder

from scripts import api_contract

EXAMPLES = Path(__file__).resolve().parents[1] / "shared/contracts/api/examples"
DEFINITIONS = {
    "commands-plan.json": "commands.CommandResult",
    "dj-plan.json": "dj.DjPlanResponse",
    "dj-place.json": "dj.DjPlacementResponse",
    "dj-repair.json": "dj.DjRepairResponse",
    "dj-transition.json": "dj.DjTransitionResponse",
    "pages-album.json": "pages.Page",
    "session.json": "session.SessionResponse",
    "sync.json": "sync.SyncDocument",
}


def test_generated_client_types_match_the_schemas():
    assert api_contract.main(["--check"]) == 0, "run python scripts/api_contract.py --write"


@pytest.mark.parametrize("name", sorted(DEFINITIONS))
def test_the_examples_clients_parse_match_the_schema(name):
    api_contract.validate_response(DEFINITIONS[name], json.loads((EXAMPLES / name).read_text()))


def test_every_example_is_checked():
    assert {path.name for path in EXAMPLES.glob("*.json")} == set(DEFINITIONS)


def _plan():
    return json.loads((EXAMPLES / "dj-plan.json").read_text())


@pytest.mark.parametrize("change, message", [
    (lambda body: body.pop("plan_id"), "missing 'plan_id'"),
    (lambda body: body["items"][0].update(renamed=1), "unexpected 'renamed'"),
    (lambda body: body["items"][1]["transition"].update(technique="scratch"), "is not one of"),
    (lambda body: body["items"][1]["transition"]["sync"].update(cycle_beats=[4]), "1 items"),
    (lambda body: body.update(direction_revision="3"), "expected number/null"),
    (lambda body: body["items"][0]["analysis"].update(beat_grid=[0.5, 1.0]), "expected number/string/boolean/null"),
])
def test_the_validator_names_what_breaks(change, message):
    body = _plan()
    change(body)
    with pytest.raises(api_contract.ContractError, match=message):
        api_contract.validate_response("dj.DjPlanResponse", body)


def test_seed_analysis_may_be_partial_but_items_may_not():
    body = _plan()
    body["seed_analysis"] = {"bpm": 120.0}
    api_contract.validate_response("dj.DjPlanResponse", body)
    del body["items"][0]["analysis"]["analysed"]
    with pytest.raises(api_contract.ContractError, match="missing 'analysed'"):
        api_contract.validate_response("dj.DjPlanResponse", body)


@pytest.mark.parametrize("remove, message", [
    (lambda body: body.pop("analysis_coverage"), "missing 'analysis_coverage'"),
    (lambda body: body["items"][0].pop("analysis"), "missing 'analysis'"),
    (lambda body: body["items"][0].pop("transition"), "missing 'transition'"),
])
def test_v6_route_retains_its_measurements_and_transition_chain(remove, message):
    body = _plan()
    remove(body)
    with pytest.raises(api_contract.ContractError, match=message):
        api_contract.validate_response("dj.DjPlanResponse", body)


@pytest.mark.parametrize("filename, remove, message", [
    ("dj-place.json", lambda body: body["items"][0].pop("analysis"), "missing 'analysis'"),
    ("dj-place.json", lambda body: body["items"][0].pop("transition"), "missing 'transition'"),
    ("dj-place.json", lambda body: body.update(v=True), "expected 1"),
    ("dj-transition.json", lambda body: body.pop("analysis"), "missing 'analysis'"),
    ("dj-transition.json", lambda body: body["transition"].update(playback_rate=float("nan")), "expected number"),
])
def test_placement_and_refinement_require_valid_measurements(filename, remove, message):
    body = json.loads((EXAMPLES / filename).read_text())
    remove(body)
    with pytest.raises(api_contract.ContractError, match=message):
        api_contract.validate_response(DEFINITIONS[filename], body)


@pytest.mark.parametrize("mimetype, message", [
    ("text/html", "expected a JSON response"),
    ("application/json", "DjPlacementResponse: missing 'v'"),
])
def test_contract_gate_uses_the_matched_request_even_with_an_environ_builder(mimetype, message):
    # dj-place answers one placement or several; the catalog accepts either
    # shape, so the body here is neither.
    app = Flask(__name__)
    routes = Blueprint("discovery", __name__)

    @routes.post("/api/discovery/music/dj-place")
    def place():
        return Response('{}', mimetype=mimetype)

    app.register_blueprint(routes)
    builder = EnvironBuilder(app, path="/api/discovery/music/dj-place?source=test", method="POST", json={})
    try:
        with pytest.raises(api_contract.ContractError, match=message):
            app.test_client().open(builder)
    finally:
        builder.close()


#: SwiftUI and Foundation types an iOS view file sees next to `SoundsibleContract`.
#: A generated type with one of these names is ambiguous in every such file.
SWIFT_TAKEN = {
    "Section", "Text", "Image", "Button", "List", "Label", "Group", "Form", "Color", "Font", "Link", "Menu",
    "Toggle", "Picker", "View", "Shape", "Path", "Table", "Grid", "Gauge", "Stepper", "Slider", "Divider",
    "Spacer", "Alert", "Animation", "Data", "Date", "URL", "UUID", "Locale", "Notification", "Measurement",
    "Progress", "Timer", "Bundle", "Scene", "App", "Window", "State", "Binding", "Environment",
}


def test_no_generated_swift_type_shadows_a_swiftui_or_foundation_name():
    names = set()
    for text in (text for path, text in api_contract.outputs().items() if path.suffix == ".swift"):
        names |= set(re.findall(r"^public (?:struct|enum|typealias) (\w+)", text, re.M))
    assert names and not names & SWIFT_TAKEN
