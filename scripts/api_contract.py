"""The API contract: validate engine responses and generate every client's types.

`shared/contracts/api/*.schema.json` (and `shared/contracts/events/`) describe
what the engine answers and emits. Each file is one namespace; `TARGETS` below
says which languages each namespace is generated for and where. The schema
rules and the validator are in `scripts/contract/schema.py`; each language has
its own emitter module next to it, so adding a language is adding a module.

    python scripts/api_contract.py --write   # regenerate every client's types
    python scripts/api_contract.py --check   # fail when any of them is out of date
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from scripts.contract import kotlin, swift, typescript  # noqa: E402
from scripts.contract.schema import ContractError, Registry, registry, validate_definition  # noqa: E402,F401

TYPESCRIPT_DIR = ROOT / "ui_web/src/lib/generated"
SWIFT_DIR = ROOT / "ios/SoundsibleKit/Sources/SoundsibleContract"
KOTLIN_DIR = ROOT / "android/app/src/main/java/com/soundsible/android/contract"

#: Which clients each namespace is generated for. The web's types are free (type
#: imports vanish from the bundle); Swift reaches the iOS app's contract module.
TARGETS = {
    "commands": ("typescript", "swift"),
    "dj": ("typescript", "swift"),
    "download_queue": ("swift",),
    "downloader_preferences": ("swift",),
    "events": ("typescript", "swift"),
    "lyrics": ("typescript", "swift"),
    "track_metadata": ("typescript", "swift"),
    "pages": ("typescript", "swift", "kotlin"),
    "session": ("typescript", "swift", "kotlin"),
    "sync": ("typescript", "swift", "kotlin"),
}


SWIFT_DEFINITIONS = {
    # Commands return a listening plan for Radio. Its wire types are shared
    # with DJ, including the optional analysis and transition fields.
    "dj": (
        "DjAnalysis", "DjMetricCoverage", "DjRouteKind", "DjTransitionPlan",
        "ListeningPlanIntent", "ListeningPlanItem", "ListeningPlanProfile", "ListeningPlanResponse",
    ),
    "events": ("DeviceCommand", "PlaybackRegistration"),
}


def outputs(contracts: Registry | None = None) -> dict[Path, str]:
    """Every generated file, with the text it should hold."""
    contracts = contracts or Registry()
    files: dict[Path, str] = {}
    partials = swift.partial_references(contracts)
    swift_any = False
    for namespace, languages in TARGETS.items():
        owner = contracts[namespace]
        if "typescript" in languages:
            files[TYPESCRIPT_DIR / f"{typescript.module_name(namespace)}.ts"] = typescript.render(owner)
        if "swift" in languages:
            swift_any = True
            files[SWIFT_DIR / f"{swift.pascal(namespace)}Contract.swift"] = swift.render(
                owner, partials, SWIFT_DEFINITIONS.get(namespace),
            )
        if "kotlin" in languages:
            files[KOTLIN_DIR / f"{swift.pascal(namespace)}Contract.kt"] = kotlin.render(owner)
            files[KOTLIN_DIR / "WireJSON.kt"] = kotlin.SUPPORT
    if swift_any:
        files[SWIFT_DIR / "JSONValue.swift"] = swift.SUPPORT
    return files


def validate_response(definition: str, body, contracts: Registry | None = None) -> None:
    """Validate `body` against `<namespace>.<Definition>`, e.g. `dj.DjPlanResponse`."""
    validate_definition(definition, body, contracts)


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--write", action="store_true")
    group.add_argument("--check", action="store_true")
    args = parser.parse_args(argv)
    contracts = Registry()
    missing = sorted(set(contracts.schemas) - set(TARGETS))
    if missing:
        print(f"no generation target declared for {', '.join(missing)} in scripts/api_contract.py TARGETS",
              file=sys.stderr)
        return 1
    files = outputs(contracts)
    if args.write:
        for path, text in files.items():
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text, encoding="utf-8")
        return 0
    stale = [path for path, text in files.items()
             if not path.exists() or path.read_text(encoding="utf-8") != text]
    for path in stale:
        print(f"{path.relative_to(ROOT)} is out of date: run python scripts/api_contract.py --write", file=sys.stderr)
    return 1 if stale else 0


if __name__ == "__main__":
    sys.exit(main())
