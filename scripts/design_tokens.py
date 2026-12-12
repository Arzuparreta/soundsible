"""The design tokens: one JSON source, generated into each platform's base layer.

`shared/contracts/design/tokens.json` holds the values every platform draws
with: colours per theme, type, spacing, radius, density per interface size,
motion. This script checks the file and writes the web's base layer,
`ui_web/src/styles/generated/baseTokens.css`, which `tokens.css` imports
before its web-only and derived rules. The rules for the file are in
docs/internal/platform/CONTRACT.md#design-tokens.

    python scripts/design_tokens.py --write   # regenerate
    python scripts/design_tokens.py --check   # fail when the generated file is stale
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "shared/contracts/design/tokens.json"
CSS = ROOT / "ui_web/src/styles/generated/baseTokens.css"
SWIFT = ROOT / "ios/SoundsibleKit/Sources/SoundsibleDesign/DesignTokens.swift"
ACCENT_VECTORS = SOURCE.with_name("accent_vectors.json")

#: The CSS rule each mode's values go in, in cascade order: a later rule of the
#: same specificity wins, which is what each axis's fallbacks describe.
SELECTORS = {
    ("size", "compact"): ":root",
    ("theme", "dark"): ":root",
    ("size", "normal"): ":root[data-interface-size='normal']",
    ("size", "large"): ":root[data-interface-size='large']",
    ("theme", "light"): ":root[data-theme='light']",
    ("theme", "high-contrast"): ":root[data-high-contrast='true']",
    ("theme", "light-high-contrast"): ":root[data-theme='light'][data-high-contrast='true']",
}

TYPES = ("color", "dimension", "number", "duration", "cubic-bezier", "font-family")
_COLOR = re.compile(r"#[0-9a-f]{3,8}|rgba?\([\d.,\s]+\)|transparent", re.IGNORECASE)
_NAME = re.compile(r"[a-z0-9]+(-[a-z0-9]+)*")


class TokenError(ValueError):
    pass


def load(path: Path = SOURCE) -> dict:
    tokens = json.loads(path.read_text(encoding="utf-8"))
    check(tokens)
    return tokens


def _modes(tokens: dict, axis: str | None) -> list[str]:
    return list(tokens["axes"][axis]["modes"]) if axis else []


def check(tokens: dict) -> None:
    """Raise TokenError at the first token that breaks the file's rules."""
    names: dict[str, dict] = {}
    for group_name, group in tokens["groups"].items():
        kind, axis = group["type"], group.get("axis")
        if kind not in TYPES:
            raise TokenError(f"{group_name}: unknown type {kind}")
        if axis is not None and axis not in tokens["axes"]:
            raise TokenError(f"{group_name}: unknown axis {axis}")
        for name, entry in group["tokens"].items():
            if not _NAME.fullmatch(name):
                raise TokenError(f"{name}: a token name is lowercase words joined by dashes")
            if name in names:
                raise TokenError(f"{name} is defined twice")
            names[name] = group
            modes = _modes(tokens, axis)
            keys = set(entry) - {"description"}
            if axis is None:
                if keys != {"value"}:
                    raise TokenError(f"{name}: a token without an axis has one `value`")
            else:
                if modes[0] not in keys or not keys <= set(modes):
                    raise TokenError(f"{name}: needs `{modes[0]}`, and only modes of {axis}")
            for mode in keys:
                _check_value(name, kind, entry[mode])
    for name, group in names.items():
        for mode, value in _values(group["tokens"][name]):
            target = _reference(value)
            if target is not None:
                if target not in names:
                    raise TokenError(f"{name}: refers to no token {target}")
                if names[target]["type"] != group["type"]:
                    raise TokenError(f"{name}: refers to {target}, a {names[target]['type']}")
    _check_cycles(names)


def _check_cycles(names: dict[str, dict]) -> None:
    """Reject self-references and cycles across `ref` and `alpha` links."""
    # State: 0 = unvisited, 1 = visiting, 2 = done.
    state: dict[str, int] = {}

    def visit(name: str, trail: list[str]) -> None:
        mark = state.get(name, 0)
        if mark == 2:
            return
        if mark == 1:
            cycle = " -> ".join([*trail[trail.index(name):], name])
            raise TokenError(f"{name}: reference cycle ({cycle})")
        state[name] = 1
        trail.append(name)
        for _, value in _values(names[name]["tokens"][name]):
            target = _reference(value)
            if target is not None:
                visit(target, trail)
        trail.pop()
        state[name] = 2

    for name in names:
        visit(name, [])


def _lookup(tokens: dict, name: str) -> tuple[dict, dict]:
    for group in tokens["groups"].values():
        if name in group["tokens"]:
            return group, group["tokens"][name]
    raise TokenError(f"unknown token {name}")


def resolve(tokens: dict, name: str, mode: str | None = None):
    """Resolve a token's value in `mode`, following axis fallbacks and `ref` links.

    Returns the concrete value in the group's type, or `{"alpha": [resolved_color, fraction]}`
    after resolving the referenced colour in the same mode.
    """
    seen: set[tuple[str, str | None]] = set()
    current_name = name
    current_mode = mode
    while True:
        group, entry = _lookup(tokens, current_name)
        axis = group.get("axis")
        if axis is None:
            raw = entry["value"]
            target_mode = None
        else:
            axis_modes = tokens["axes"][axis]["modes"]
            if current_mode is None:
                target_mode = next(iter(axis_modes))
            elif current_mode in axis_modes:
                target_mode = current_mode
            else:
                raise TokenError(f"{current_name}: unknown mode {current_mode!r} for axis {axis}")
            chain = [target_mode, *axis_modes[target_mode]]
            raw = next((entry[m] for m in chain if m in entry), None)
            if raw is None:
                raise TokenError(f"{current_name}: no value for mode {target_mode!r}")

        key = (current_name, target_mode)
        if key in seen:
            raise TokenError(f"{current_name}: reference cycle")
        seen.add(key)

        if isinstance(raw, dict) and "ref" in raw:
            current_name = raw["ref"]
            ref_group, _ = _lookup(tokens, current_name)
            current_mode = target_mode if ref_group.get("axis") == axis else None
            continue
        if isinstance(raw, dict) and "alpha" in raw:
            target, fraction = raw["alpha"]
            resolved_target = resolve(tokens, target, target_mode)
            return {"alpha": [resolved_target, fraction]}
        return raw


def _values(entry: dict):
    return [(mode, value) for mode, value in entry.items() if mode != "description"]


def _reference(value):
    if isinstance(value, dict):
        return value["ref"] if "ref" in value else value["alpha"][0]
    return None


def _check_value(name: str, kind: str, value) -> None:
    if isinstance(value, dict):
        if set(value) == {"ref"} and isinstance(value["ref"], str):
            return
        if (set(value) == {"alpha"} and kind == "color" and isinstance(value["alpha"], list)
                and len(value["alpha"]) == 2 and isinstance(value["alpha"][0], str)
                and type(value["alpha"][1]) in (int, float) and 0 < value["alpha"][1] < 1):
            return
        raise TokenError(f"{name}: a derived value is {{ref: name}} or, for a colour, {{alpha: [name, fraction]}}")
    ok = {
        "color": lambda v: isinstance(v, str) and _COLOR.fullmatch(v),
        "dimension": lambda v: type(v) in (int, float) and v >= 0,
        "number": lambda v: type(v) in (int, float),
        "duration": lambda v: type(v) is int and v >= 0,
        "cubic-bezier": lambda v: isinstance(v, list) and len(v) == 4 and all(type(x) in (int, float) for x in v),
        "font-family": lambda v: isinstance(v, list) and v and all(isinstance(x, str) and x for x in v),
    }[kind](value)
    if not ok:
        raise TokenError(f"{name}: {value!r} is not a {kind}")


def _number(value) -> str:
    return format(value, "g")


def css_value(kind: str, value) -> str:
    if isinstance(value, dict):
        if "ref" in value:
            return f"var(--{value['ref']})"
        name, fraction = value["alpha"]
        return f"color-mix(in srgb, var(--{name}) {_number(round(fraction * 100, 4))}%, transparent)"
    if kind == "dimension":
        return f"{_number(value)}px" if value else "0"
    if kind == "duration":
        return f"{value}ms"
    if kind == "cubic-bezier":
        return f"cubic-bezier({', '.join(_number(x) for x in value)})"
    if kind == "font-family":
        return ", ".join(f"'{family}'" if " " in family else family for family in value)
    return _number(value) if kind == "number" else value


def render_css(tokens: dict) -> str:
    rules: dict[str, list[str]] = {selector: [] for selector in dict.fromkeys(SELECTORS.values())}
    for group_name, group in tokens["groups"].items():
        kind, axis = group["type"], group.get("axis")
        for name, entry in group["tokens"].items():
            if axis is None:
                rules[":root"].append(f"  --{name}: {css_value(kind, entry['value'])};")
                continue
            for mode in _modes(tokens, axis):
                if mode in entry:
                    rules[SELECTORS[(axis, mode)]].append(f"  --{name}: {css_value(kind, entry[mode])};")
    out = [
        "/* Generated by scripts/design_tokens.py from shared/contracts/design/tokens.json.",
        " * Do not edit: change the tokens and run `python scripts/design_tokens.py --write`.",
        " * The web-only and derived rules are in ../tokens.css, which imports this first. */",
    ]
    for selector, lines in rules.items():
        if lines:
            out += ["", f"{selector} {{", *lines, "}"]
    return "\n".join(out) + "\n"


def _swift_name(name: str) -> str:
    first, *parts = name.split("-")
    return first + "".join(part.capitalize() for part in parts)


def _swift_color(value) -> str:
    if isinstance(value, dict):
        base, opacity = value["alpha"]
        return f"{_swift_color(base)}.withOpacity({_number(opacity)})"
    if value == "transparent":
        return "SRGBColor(0, 0, 0, opacity: 0)"
    if value.startswith("#"):
        digits = value[1:]
        if len(digits) in (3, 4):
            digits = "".join(digit * 2 for digit in digits)
        red, green, blue, *alpha = [int(digits[i:i + 2], 16) for i in range(0, len(digits), 2)]
        fractional_alpha = _number(alpha[0] / 255) if alpha else None
    else:
        red, green, blue, *alpha = value[value.index("(") + 1:-1].split(",")
        fractional_alpha = alpha[0].strip() if alpha else None
    opacity = f", opacity: {fractional_alpha}" if fractional_alpha is not None else ""
    return f"SRGBColor({red}, {green}, {blue}{opacity})"


def _swift_value(kind: str, value):
    if kind == "color":
        return "SRGBColor", _swift_color(value)
    if kind == "font-family":
        return "[String]", json.dumps(value, ensure_ascii=False)
    if kind == "cubic-bezier":
        points = ", ".join(_number(point) for point in value)
        return "(Double, Double, Double, Double)", f"({points})"
    return "Double", _number(value)


def render_swift(tokens: dict) -> str:
    by_axis: dict[str | None, list[tuple[str, str]]] = {"theme": [], "size": [], None: []}
    for group in tokens["groups"].values():
        by_axis[group.get("axis")].extend((name, group["type"]) for name in group["tokens"])
    out = [
        "// Generated by scripts/design_tokens.py from shared/contracts/design/tokens.json.",
        "// Do not edit: change the tokens and run `python scripts/design_tokens.py --write`.",
        "",
        "public enum DesignTokens {",
    ]
    for axis, container in [("theme", "Palette"), ("size", "Density")]:
        fields = by_axis[axis]
        out.append(f"    public struct {container}: Sendable {{")
        for name, kind in fields:
            declaration, _ = _swift_value(kind, resolve(tokens, name))
            out.append(f"        public let {_swift_name(name)}: {declaration}")
        out += ["    }", ""]
        for mode in _modes(tokens, axis):
            out.append(f"    public static let {_swift_name(mode)} = {container}(")
            arguments = []
            for name, kind in fields:
                _, value = _swift_value(kind, resolve(tokens, name, mode))
                arguments.append(f"        {_swift_name(name)}: {value}")
            out += [",\n".join(arguments), "    )", ""]
    for name, kind in by_axis[None]:
        declaration, value = _swift_value(kind, resolve(tokens, name))
        out.append(f"    public static let {_swift_name(name)}: {declaration} = {value}")
    accent = json.loads(ACCENT_VECTORS.read_text(encoding="utf-8"))
    out += ["", f"    static let accentBoundaryBlend = {_number(accent['boundary_blend'])}"]
    for scheme, bounds in accent["stage_bounds"].items():
        arguments = ", ".join(f"{key}: {_swift_color(value)}" for key, value in bounds.items())
        out.append(f"    static let {scheme}AccentBounds = ({arguments})")
    return "\n".join([*out, "}", ""])


# Built-in selections map to a forced scheme. System delegates to the OS.
DEFAULT_COLOR_MODE = "system"
COLOR_MODES = {"system": None, "dark": "dark", "light": "light"}
ACCENT_DEFAULTS = {"builtIn": "artwork", "custom": "fixed"}


def render_web_appearance() -> str:
    schemes = [scheme for scheme in COLOR_MODES.values() if scheme is not None]
    return f"""// Generated by scripts/design_tokens.py. Do not edit.
// @ts-check

export const DEFAULT_COLOR_MODE = {json.dumps(DEFAULT_COLOR_MODE)};
export const COLOR_MODES = /** @type {{const}} */ ({json.dumps(list(COLOR_MODES))});
export const COLOR_SCHEMES = /** @type {{const}} */ ({json.dumps(schemes)});
const forcedSchemes = /** @type {{const}} */ ({json.dumps(COLOR_MODES)});
const accentDefaults = /** @type {{const}} */ ({json.dumps(ACCENT_DEFAULTS)});

/** @param {{typeof COLOR_MODES[number]}} mode */
export function forcedColorScheme(mode) {{
  return forcedSchemes[mode];
}}

/** @param {{'artwork' | 'fixed' | undefined}} preferred @param {{boolean}} customTheme */
export function resolveAccentSource(preferred, customTheme) {{
  return preferred ?? accentDefaults[customTheme ? 'custom' : 'builtIn'];
}}

/** @param {{'artwork' | 'fixed'}} source @param {{boolean}} highContrast */
export function usesArtworkAccent(source, highContrast) {{
  return source === 'artwork' && !highContrast;
}}
"""


def render_swift_appearance() -> str:
    modes = "\n".join(f"    case {mode}" for mode in COLOR_MODES)
    schemes = "\n".join(f"    case {scheme}" for scheme in COLOR_MODES.values() if scheme is not None)
    overrides = "\n".join(
        f"        case .{mode}: {'.' + scheme if scheme else 'nil'}" for mode, scheme in COLOR_MODES.items()
    )
    return f"""// Generated by scripts/design_tokens.py. Do not edit.

public enum BuiltInColorScheme: Sendable {{
{schemes}
}}

public enum BuiltInColorMode: String, CaseIterable, Sendable {{
{modes}

    public static let defaultMode: Self = .{DEFAULT_COLOR_MODE}

    public var forcedScheme: BuiltInColorScheme? {{
        switch self {{
{overrides}
        }}
    }}
}}

public enum AccentSource: String, Sendable {{
    case artwork
    case fixed

    public static let builtInDefault: Self = .{ACCENT_DEFAULTS["builtIn"]}

    public func usesArtwork(highContrast: Bool) -> Bool {{
        self == .artwork && !highContrast
    }}
}}
"""


def outputs(tokens: dict | None = None) -> dict[Path, str]:
    tokens = tokens or load()
    return {
        CSS: render_css(tokens),
        SWIFT: render_swift(tokens),
        SWIFT.with_name("AppearancePolicy.swift"): render_swift_appearance(),
        ROOT / "ui_web/src/boot/appearancePolicy.js": render_web_appearance(),
    }


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--write", action="store_true")
    group.add_argument("--check", action="store_true")
    args = parser.parse_args(argv)
    try:
        files = outputs()
    except TokenError as error:
        print(f"{SOURCE.relative_to(ROOT)}: {error}", file=sys.stderr)
        return 1
    if args.write:
        for path, text in files.items():
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text, encoding="utf-8")
        return 0
    stale = [path for path, text in files.items() if not path.exists() or path.read_text(encoding="utf-8") != text]
    for path in stale:
        print(f"{path.relative_to(ROOT)} is out of date: run python scripts/design_tokens.py --write", file=sys.stderr)
    return 1 if stale else 0


if __name__ == "__main__":
    sys.exit(main())
