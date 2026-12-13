"""Design tokens (`shared/contracts/design/tokens.json`), CSS generator, and accent vectors."""

import copy
import json
import re
from pathlib import Path

import pytest

from scripts import design_tokens

DESIGN_DIR = Path(__file__).resolve().parents[1] / "shared/contracts/design"
ACCENT_VECTORS = DESIGN_DIR / "accent_vectors.json"
CUSTOM_THEME_VECTORS = DESIGN_DIR / "custom_theme_vectors.json"
HEX_COLOR = re.compile(r"^#[0-9a-f]{6}$")
ACCENT_ROLES = {"ink-on-accent", "accent", "accent-hover", "accent-press", "accent-ink", "accent-ink-hover"}
CUSTOM_THEME_TOKENS = {
    "bg-base", "bg-raised", "bg-elevated", "bg-inset", "bg-hover", "bg-active",
    "hairline", "hairline-strong", "ink-primary", "ink-secondary", "ink-tertiary",
    *ACCENT_ROLES, "selection-bg", "info", "success", "warning", "danger", "ink-on-danger",
}


def test_generated_design_tokens_match_source():
    assert design_tokens.main(["--check"]) == 0, "run python scripts/design_tokens.py --write"


def _minimal_tokens() -> dict:
    return {
        "axes": {
            "theme": {"modes": {"dark": [], "light": ["dark"]}},
            "size": {"modes": {"compact": [], "normal": ["compact"]}},
        },
        "groups": {
            "surface": {
                "type": "color",
                "axis": "theme",
                "tokens": {
                    "bg-base": {"dark": "#0c0c0e", "light": "#f6f6f7"},
                    "bg-copy": {"dark": {"ref": "bg-base"}},
                },
            },
            "space": {
                "type": "dimension",
                "axis": "size",
                "tokens": {
                    "space-sm": {"compact": 8, "normal": 9},
                },
            },
        },
    }


@pytest.mark.parametrize("mutate, message", [
    (
        lambda doc: doc["groups"]["surface"]["tokens"].update({"Bad_Name": {"dark": "#000000"}}),
        "lowercase words joined by dashes",
    ),
    (
        lambda doc: doc["groups"].update({"other": {"type": "color", "axis": "theme", "tokens": {"bg-base": {"dark": "#111111"}}}}),
        "defined twice",
    ),
    (
        lambda doc: doc["groups"]["surface"].update({"type": "shadow"}),
        "unknown type",
    ),
    (
        lambda doc: doc["groups"]["surface"].update({"axis": "contrast"}),
        "unknown axis",
    ),
    (
        lambda doc: doc["groups"]["surface"]["tokens"]["bg-base"].pop("dark"),
        "needs `dark`",
    ),
    (
        lambda doc: doc["groups"]["surface"]["tokens"]["bg-base"].update({"oled": "#000000"}),
        "only modes of theme",
    ),
    (
        lambda doc: doc["groups"]["space"]["tokens"].update({"space-neg": {"compact": -4}}),
        "is not a dimension",
    ),
    (
        lambda doc: doc["groups"].update({"dur": {"type": "duration", "tokens": {"dur-bad": {"value": 1.5}}}}),
        "is not a duration",
    ),
    (
        lambda doc: doc["groups"]["surface"]["tokens"].update({"bad-color": {"dark": "chartreuse"}}),
        "is not a color",
    ),
    (
        lambda doc: doc["groups"].update({"ease": {"type": "cubic-bezier", "tokens": {"ease-bad": {"value": [0.1, 0.2, 0.3]}}}}),
        "is not a cubic-bezier",
    ),
    (
        lambda doc: doc["groups"]["surface"]["tokens"].update({"dangling": {"dark": {"ref": "missing-token"}}}),
        "refers to no token",
    ),
    (
        lambda doc: doc["groups"]["surface"]["tokens"].update({"wrong-type": {"dark": {"ref": "space-sm"}}}),
        "refers to space-sm, a dimension",
    ),
    (
        lambda doc: doc["groups"]["surface"]["tokens"].update({"bad-alpha": {"dark": {"alpha": ["bg-base", 1.2]}}}),
        "derived value",
    ),
    (
        lambda doc: doc["groups"]["surface"]["tokens"].update({
            "cycle-a": {"dark": {"ref": "cycle-b"}},
            "cycle-b": {"dark": {"ref": "cycle-a"}},
        }),
        "reference cycle",
    ),
])
def test_check_rejects_broken_tokens(mutate, message):
    doc = copy.deepcopy(_minimal_tokens())
    mutate(doc)
    with pytest.raises(design_tokens.TokenError, match=message):
        design_tokens.check(doc)


def test_resolve_follows_mode_fallbacks_and_references():
    tokens = design_tokens.load()
    assert design_tokens.resolve(tokens, "bg-base", "dark") == "#0c0c0e"
    assert design_tokens.resolve(tokens, "bg-base", "high-contrast") == "#0c0c0e"
    assert design_tokens.resolve(tokens, "bg-base", "light-high-contrast") == "#f6f6f7"
    assert design_tokens.resolve(tokens, "hairline", "light-high-contrast") == "#9696a1"

    assert design_tokens.resolve(tokens, "accent-soft", "dark") == {"alpha": ["#bcbfc6", 0.14]}
    assert design_tokens.resolve(tokens, "accent-soft", "light") == {"alpha": ["#464a54", 0.14]}
    assert design_tokens.resolve(tokens, "accent-soft", "high-contrast") == "rgba(226, 228, 233, 0.22)"
    assert design_tokens.resolve(tokens, "accent-soft", "light-high-contrast") == "rgba(46, 49, 56, 0.16)"

    assert design_tokens.resolve(tokens, "download-ink", "dark") == "#34c759"
    assert design_tokens.resolve(tokens, "download-ink", "light") == "#16803c"
    assert design_tokens.resolve(tokens, "download-ink", "light-high-contrast") == "#16803c"

    assert design_tokens.resolve(tokens, "browse-card-gap", "compact") == 16
    assert design_tokens.resolve(tokens, "browse-card-gap", "normal") == 18
    assert design_tokens.resolve(tokens, "browse-card-gap", "large") == 20


def test_accent_vectors_are_well_formed():
    data = json.loads(ACCENT_VECTORS.read_text(encoding="utf-8"))
    vectors = data["vectors"]
    assert vectors
    names = set()
    for vector in vectors:
        assert vector["name"] not in names
        names.add(vector["name"])
        assert vector["scheme"] in {"dark", "light"}
        assert HEX_COLOR.fullmatch(vector["seed"])
        assert HEX_COLOR.fullmatch(vector["canvas"])
        expected = vector["expected"]
        assert set(expected) == ACCENT_ROLES
        for value in expected.values():
            assert HEX_COLOR.fullmatch(value)


def test_custom_theme_vectors_are_well_formed():
    data = json.loads(CUSTOM_THEME_VECTORS.read_text(encoding="utf-8"))
    vectors = data["vectors"]
    assert vectors
    names = set()
    for vector in vectors:
        assert vector["name"] not in names
        names.add(vector["name"])
        assert vector["requested_scheme"] in {None, "dark", "light"}
        assert vector["expected_scheme"] in {"dark", "light"}
        assert HEX_COLOR.fullmatch(vector["canvas"])
        assert HEX_COLOR.fullmatch(vector["accent"])
        tokens = vector["tokens"]
        assert set(tokens) == CUSTOM_THEME_TOKENS
        for value in tokens.values():
            assert HEX_COLOR.fullmatch(value)
