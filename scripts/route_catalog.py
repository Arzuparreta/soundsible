"""The route catalog: what every engine route is for, who calls it, and what happens to it.

`shared/contracts/routes.json` declares one entry per route the engine serves,
keyed by `"<METHOD> <rule>"`:

    channel    session | sync | pages | commands | media   (the API channels)
               app        a web app's documents and assets (`/player/`, `/tv/`, ...)
               subsonic   the OpenSubsonic protocol under `/rest`
    audience   public     part of a versioned contract: clients that ship apart
                          from the engine (the Android APK and its packaged web
                          bundle, the iOS app) reach it, so it changes only
                          additively while its major is served
               web        only the web apps this engine serves itself; changes freely
               interop    third-party protocols and agents (`/rest`, `/api/agent`)
    fate       keep | replaced (by `replaced_by`, kept while its major is served)
    response   optional: the definition (`<namespace>.<Definition>`, or a list of
               them, any of which may match) a successful JSON answer follows;
               tests/conftest.py validates every such answer in every test
    consumers  derived, never edited: which clients' sources name the route

The consumers are found by scanning the clients' sources for `/api/` paths:
the web entries by following their imports (`main/main.tsx` is `web`,
`main/mobile/main.tsx` is `android` — the bundle packaged in the APK —,
`tv/main.tsx`, `classic/main.tsx`), Android's Kotlin (`android-native`, and
`auto` for the Android Auto browse tree), iOS's Swift and the desktop shell's
Rust. A path a client builds at run time is matched segment by segment, so an
interpolated segment matches any value. The scan over-approximates: a comment
naming a route counts as a call. That errs towards `public`, which is the safe
side.

    python scripts/route_catalog.py --write   # refresh consumers, keep declarations
    python scripts/route_catalog.py --check   # what tests/test_route_catalog.py checks
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CATALOG = ROOT / "shared/contracts/routes.json"
WEB_SRC = ROOT / "ui_web/src"

CHANNELS = ("session", "sync", "pages", "commands", "media", "app", "subsonic")
AUDIENCES = ("public", "web", "interop")
FATES = ("keep", "replaced")
#: Clients that ship apart from the engine: whatever they call is a contract.
LAGGING = ("android", "android-native", "auto", "ios")
#: Where the engine gets things from is its own business: these names live in
#: provider adapters and provenance fields, never in a versioned path.
PROVIDERS = ("youtube", "deezer", "musicbrainz", "itunes", "wikidata", "openopus", "lastfm", "listenbrainz")

WEB_ENTRIES = {
    "web": "main/main.tsx",
    "android": "main/mobile/main.tsx",
    "tv": "tv/main.tsx",
    "classic": "classic/main.tsx",
}

_IMPORT = re.compile(
    r"""(?:import|export)\s[^'"]*?from\s+['"]([^'"]+)['"]"""
    r"""|import\s*\(\s*['"]([^'"]+)['"]\s*\)"""
    r"""|^import\s+['"]([^'"]+)['"]""",
    re.M,
)


# --- The engine ---------------------------------------------------------------


def engine_routes(app=None) -> dict[str, str]:
    """`"<METHOD> <rule>"` -> the module that serves it, for every route but Flask's own."""
    if app is None:
        sys.path.insert(0, str(ROOT))
        from shared.api import app
    routes = {}
    for rule in app.url_map.iter_rules():
        if rule.endpoint == "static":
            continue
        module = getattr(app.view_functions[rule.endpoint], "__module__", "")
        for method in sorted(rule.methods - {"HEAD", "OPTIONS"}):
            routes[f"{method} {rule.rule}"] = module
    return routes


def _rule_pattern(rule: str) -> re.Pattern:
    out, pos = [], 0
    for match in re.finditer(r"<(?:(\w+):)?(\w+)>", rule):
        out.append(re.escape(rule[pos:match.start()]))
        out.append(".+" if match.group(1) == "path" else "[^/]+")
        pos = match.end()
    out.append(re.escape(rule[pos:]))
    return re.compile("".join(out))


# --- The clients ----------------------------------------------------------------


def _resolve_import(base: Path, spec: str) -> Path | None:
    if not spec.startswith("."):
        return None
    target = (base.parent / spec).resolve()
    for candidate in (target, *(Path(str(target) + ext) for ext in (".ts", ".tsx")),
                      target / "index.ts", target / "index.tsx"):
        if candidate.is_file() and candidate.suffix in (".ts", ".tsx"):
            return candidate
    return None


def reachable(entry: str) -> set[Path]:
    """The web sources an entry reaches through its imports, tests excluded."""
    seen: set[Path] = set()
    stack = [WEB_SRC / entry]
    while stack:
        path = stack.pop()
        if path in seen:
            continue
        seen.add(path)
        for match in _IMPORT.finditer(path.read_text(encoding="utf-8")):
            target = _resolve_import(path, next(group for group in match.groups() if group))
            if target is not None and ".test." not in target.name:
                stack.append(target)
    return seen


def _skip_interpolation(text: str, pos: int, opener: str, closer: str) -> int:
    """The index after the interpolation whose opener sits at `pos`."""
    depth, pos = 0, pos
    while pos < len(text):
        if text[pos] == opener:
            depth += 1
        elif text[pos] == closer:
            depth -= 1
            if depth == 0:
                return pos + 1
        pos += 1
    return pos


#: Characters that end a path inside source code.
_PATH_END = set("'\"` \t\n?#,;)<>&")


def paths_in(text: str) -> set[str]:
    """Every `/api/...` path in `text`, an interpolated segment written as `*`.

    TypeScript and Kotlin `${...}`, Kotlin `$name`, Swift `\\(...)` and Rust
    `{name}` all count as interpolation. A path that ends in `/` is the start of
    a concatenation and is kept with its slash.
    """
    found = set()
    for start in (match.start() for match in re.finditer(r"/api/", text)):
        out, pos = [], start
        while pos < len(text):
            char = text[pos]
            if text.startswith("${", pos):
                pos = _skip_interpolation(text, pos + 1, "{", "}")
                out.append("*")
            elif text.startswith("\\(", pos):
                pos = _skip_interpolation(text, pos + 1, "(", ")")
                out.append("*")
            elif char == "$" and pos + 1 < len(text) and (text[pos + 1].isalpha() or text[pos + 1] == "_"):
                pos += 1
                while pos < len(text) and (text[pos].isalnum() or text[pos] == "_"):
                    pos += 1
                out.append("*")
            elif char == "{":
                pos = _skip_interpolation(text, pos, "{", "}")
                out.append("*")
            elif char in _PATH_END:
                break
            else:
                out.append(char)
                pos += 1
        path = re.sub(r"\*+", "*", "".join(out))
        # `/api/` alone, or `/api/` followed only by an interpolation, names no route.
        if path.strip("/*") not in ("api", ""):
            found.add(path)
    return found


#: Types generated from the contract schemas (`scripts/api_contract.py`).
GENERATED = ROOT / "ui_web/src/lib/generated"


def client_paths() -> dict[str, set[str]]:
    """Each client, with the `/api/` paths its sources name."""
    clients: dict[str, set[str]] = {}
    for client, entry in WEB_ENTRIES.items():
        clients[client] = set().union(*(paths_in(path.read_text(encoding="utf-8"))
                                        for path in reachable(entry) if GENERATED not in path.parents))
    native = ROOT / "android/app/src/main"
    clients["android-native"], clients["auto"] = set(), set()
    for path in sorted(native.rglob("*.kt")):
        if "contract" in path.relative_to(native).parts:
            continue
        client = "auto" if path.name.startswith(("ProgramCar", "CarStation", "CarCollection")) else "android-native"
        clients[client] |= paths_in(path.read_text(encoding="utf-8"))
    clients["ios"] = set()
    for path in sorted((ROOT / "ios").rglob("*.swift")):
        # Generated contract types describe answers; their comments call nothing.
        if not {"Tests", ".build", "SoundsibleContract"} & set(path.parts):
            clients["ios"] |= paths_in(path.read_text(encoding="utf-8"))
    clients["desktop"] = set()
    for path in sorted((ROOT / "desktop-shell/src-tauri/src").rglob("*.rs")):
        clients["desktop"] |= paths_in(path.read_text(encoding="utf-8"))
    return clients


def _client_pattern(path: str) -> re.Pattern:
    """A client path as a pattern: an interpolation may be any text, slashes
    included, and a trailing `/` is a concatenation that continues the path."""
    body = ".*".join(re.escape(part) for part in path.split("*"))
    return re.compile(body + (".+" if path.endswith("/") else ""))


def _rule_sample(rule: str) -> str:
    """A concrete path the rule serves."""
    return re.sub(r"<path:\w+>", "p/q", re.sub(r"<(?!path:)(?:\w+:)?\w+>", "v", rule))


def calls(path: str, rule: str, rule_pattern: re.Pattern) -> bool:
    """Whether a client path can be a request for `rule`.

    Either direction: the rule's variable stands for the client's literal
    (`/api/library/tracks/x` → `/api/library/tracks/<track_id>`), or the
    client's interpolation stands for the rule's literal
    (`/api/classic/${path}` → `/api/classic/home`).
    """
    sample = path.replace("*", "x") + ("x" if path.endswith("/") else "")
    return bool(rule_pattern.fullmatch(sample) or _client_pattern(path).fullmatch(_rule_sample(rule)))


def consumers(routes, clients: dict[str, set[str]]) -> dict[str, list[str]]:
    """Each route key, with the clients whose shipped code names it (any method of its rule)."""
    by_rule: dict[str, set[str]] = {}
    patterns = {rule: _rule_pattern(rule) for rule in {key.split(" ", 1)[1] for key in routes}}
    for client, paths in clients.items():
        for path in paths:
            for rule, pattern in patterns.items():
                if calls(path, rule, pattern):
                    by_rule.setdefault(rule, set()).add(client)
    return {key: sorted(by_rule.get(key.split(" ", 1)[1], ())) for key in routes}


# --- The catalog ----------------------------------------------------------------


def load() -> dict:
    return json.loads(CATALOG.read_text(encoding="utf-8"))


def dump(catalog: dict) -> str:
    """One route per line, so a diff shows exactly which declaration changed."""
    lines = ["{"]
    for name, value in catalog.items():
        if name == "routes":
            continue
        lines.append(f"  {json.dumps(name)}: {json.dumps(value, ensure_ascii=False)},")
    lines.append('  "routes": {')
    keys = sorted(catalog["routes"], key=lambda key: (key.split(" ", 1)[1], key.split(" ", 1)[0]))
    for index, key in enumerate(keys):
        comma = "," if index < len(keys) - 1 else ""
        lines.append(f"    {json.dumps(key)}: {json.dumps(catalog['routes'][key], ensure_ascii=False)}{comma}")
    lines.append("  }")
    lines.append("}")
    return "\n".join(lines) + "\n"


def _definitions_exist(names) -> list[str]:
    if str(ROOT) not in sys.path:
        sys.path.insert(0, str(ROOT))
    from scripts.contract.schema import ContractError, registry

    missing = []
    for name in [names] if isinstance(names, str) else names:
        try:
            registry().definition(name)
        except ContractError:
            missing.append(name)
    return missing


def problems(catalog: dict, routes, found: dict[str, list[str]]) -> list[str]:
    """Everything wrong with the catalog against the engine and the clients."""
    out = []
    declared = catalog["routes"]
    for key in sorted(set(routes) - set(declared)):
        out.append(f"{key}: served but not declared in {CATALOG.relative_to(ROOT)}")
    for key in sorted(set(declared) - set(routes)):
        out.append(f"{key}: declared but not served")
    for key in sorted(set(declared) & set(routes)):
        entry = declared[key]
        path = key.split(" ", 1)[1]
        if entry.get("channel") not in CHANNELS:
            out.append(f"{key}: channel {entry.get('channel')!r} is not one of {CHANNELS}")
        if entry.get("audience") not in AUDIENCES:
            out.append(f"{key}: audience {entry.get('audience')!r} is not one of {AUDIENCES}")
        if entry.get("fate") not in FATES:
            out.append(f"{key}: fate {entry.get('fate')!r} is not one of {FATES}")
        if (entry.get("fate") == "replaced") != bool(entry.get("replaced_by")):
            out.append(f"{key}: a replaced route names its replacement in replaced_by, and only then")
        if entry.get("replaced_by") and entry["replaced_by"] not in declared:
            out.append(f"{key}: replaced_by {entry['replaced_by']!r} is not a declared route")
        for name in _definitions_exist(entry.get("response", [])):
            out.append(f"{key}: response {name!r} is no contract definition")
        if entry.get("consumers", []) != found.get(key, []):
            out.append(f"{key}: consumers are {found.get(key, [])}, the catalog says {entry.get('consumers', [])}"
                       " (python scripts/route_catalog.py --write)")
        lagging = sorted(set(found.get(key, [])) & set(LAGGING))
        if lagging and entry.get("audience") != "public":
            out.append(f"{key}: called by {', '.join(lagging)}, which ship apart from the engine, so it must be public")
        if re.match(r"/api/v\d+/", path):
            if entry.get("audience") != "public":
                out.append(f"{key}: everything under a contract major is public")
            named = [name for name in PROVIDERS if name in path.lower()]
            if named:
                out.append(f"{key}: a versioned path names a provider ({', '.join(named)})")
    return out


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--write", action="store_true")
    group.add_argument("--check", action="store_true")
    args = parser.parse_args(argv)
    routes = engine_routes()
    catalog = load()
    found = consumers(routes, client_paths())
    if args.write:
        for key, entry in catalog["routes"].items():
            if key in found:
                entry["consumers"] = found[key]
        CATALOG.write_text(dump(catalog), encoding="utf-8")
    remaining = problems(load(), routes, found)
    for line in remaining:
        print(line, file=sys.stderr)
    return 1 if remaining else 0


if __name__ == "__main__":
    sys.exit(main())
