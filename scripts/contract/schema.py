"""The contract schemas: loading them, resolving references across files, validating.

Every `shared/contracts/api/<name>.schema.json` is one namespace, `<name>`. A
definition is named `<namespace>.<Definition>` (`pages.Page`, `dj.DjPlanResponse`).
Inside a file, `{"$ref": "#/$defs/X"}` names a definition of the same file and
`{"$ref": "refs.schema.json#/$defs/Ref"}` one of another file.

The subset of JSON Schema the files use: type, enum, const, properties,
required, additionalProperties, items, prefixItems, minItems, maxItems, anyOf, pattern,
$ref, description — plus two keywords of our own: `$extends`, which copies
another definition's properties and required names (the child's win), and
`partial`, on a reference, which waives the referenced definition's required
names.
"""

from __future__ import annotations

import json
import math
import re
from functools import lru_cache
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCHEMA_DIRS = (ROOT / "shared/contracts/api", ROOT / "shared/contracts/events")
SUFFIX = ".schema.json"

_TYPES = {
    "string": lambda v: isinstance(v, str),
    "number": lambda v: type(v) is int or isinstance(v, float) and math.isfinite(v),
    "integer": lambda v: isinstance(v, int) and not isinstance(v, bool),
    "boolean": lambda v: isinstance(v, bool),
    "null": lambda v: v is None,
    "array": lambda v: isinstance(v, list),
    "object": lambda v: isinstance(v, dict),
}


class ContractError(ValueError):
    pass


class Schema:
    """One schema file: its namespace, its definitions, and the registry it lives in."""

    def __init__(self, namespace: str, path: Path, document: dict, registry: "Registry"):
        self.namespace = namespace
        self.path = path
        self.document = document
        self.registry = registry

    @property
    def defs(self) -> dict:
        return self.document.get("$defs", {})

    @property
    def relative_path(self) -> str:
        return self.path.relative_to(ROOT).as_posix()

    def resolve(self, ref: str) -> tuple["Schema", str, dict]:
        """The schema file, definition name and definition a `$ref` names."""
        target, _, pointer = ref.partition("#")
        if not pointer.startswith("/$defs/"):
            raise ContractError(f"{self.namespace}: unsupported reference {ref}")
        owner = self if not target else self.registry.by_file(target)
        name = pointer[len("/$defs/"):]
        if name not in owner.defs:
            raise ContractError(f"{self.namespace}: {ref} names no definition")
        return owner, name, owner.defs[name]

    def expand(self, schema: dict) -> dict:
        """`schema` with its `$extends` chain merged in (same file or another)."""
        if "$extends" not in schema:
            return schema
        owner, _, parent_schema = self.resolve(schema["$extends"])
        parent = owner.expand(parent_schema)
        merged = {**parent, **{k: v for k, v in schema.items() if k != "$extends"}}
        merged["properties"] = {**parent.get("properties", {}), **schema.get("properties", {})}
        merged["required"] = [*parent.get("required", []),
                              *[n for n in schema.get("required", []) if n not in parent.get("required", [])]]
        return merged


class Registry:
    """Every schema file under the contract directories."""

    def __init__(self, directories=SCHEMA_DIRS):
        self.schemas: dict[str, Schema] = {}
        for directory in directories:
            for path in sorted(Path(directory).glob(f"*{SUFFIX}")):
                namespace = path.name[: -len(SUFFIX)]
                if namespace in self.schemas:
                    raise ContractError(f"two schema files are named {namespace}")
                document = json.loads(path.read_text(encoding="utf-8"))
                self.schemas[namespace] = Schema(namespace, path, document, self)
        # Swift and Kotlin put every definition in one module, so a name is
        # unique across files, not only within one.
        seen: dict[str, str] = {}
        for namespace, schema in self.schemas.items():
            for name in schema.defs:
                if name in seen:
                    raise ContractError(f"{name} is defined in both {seen[name]} and {namespace}")
                seen[name] = namespace

    def __getitem__(self, namespace: str) -> Schema:
        return self.schemas[namespace]

    def by_file(self, filename: str) -> Schema:
        namespace = Path(filename).name
        if not namespace.endswith(SUFFIX) or namespace[: -len(SUFFIX)] not in self.schemas:
            raise ContractError(f"no schema file {filename}")
        return self.schemas[namespace[: -len(SUFFIX)]]

    def definition(self, qualified: str) -> tuple[Schema, dict]:
        namespace, _, name = qualified.partition(".")
        if namespace not in self.schemas or name not in self.schemas[namespace].defs:
            raise ContractError(f"no definition {qualified}")
        schema = self.schemas[namespace]
        return schema, schema.defs[name]


@lru_cache(maxsize=1)
def registry() -> Registry:
    return Registry()


def _same_scalar(value, literal) -> bool:
    if _TYPES["number"](literal):
        return _TYPES["number"](value) and value == literal
    return type(value) is type(literal) and value == literal


def validate(instance, schema: dict, owner: Schema, path: str = "$", *, partial: bool = False) -> None:
    """Raise ContractError naming the first place `instance` breaks `schema`."""
    if "$ref" in schema:
        target_owner, _, target = owner.resolve(schema["$ref"])
        validate(instance, target_owner.expand(target), target_owner, path,
                 partial=partial or bool(schema.get("partial")))
        return
    schema = owner.expand(schema)
    if "anyOf" in schema:
        errors = []
        for option in schema["anyOf"]:
            try:
                validate(instance, option, owner, path)
                break
            except ContractError as error:
                errors.append(str(error))
        else:
            raise ContractError(f"{path}: matches no option ({'; '.join(errors)})")
    if "const" in schema and not _same_scalar(instance, schema["const"]):
        raise ContractError(f"{path}: expected {schema['const']!r}, got {instance!r}")
    if "enum" in schema and not any(_same_scalar(instance, value) for value in schema["enum"]):
        raise ContractError(f"{path}: {instance!r} is not one of {schema['enum']!r}")
    if "type" in schema:
        kinds = schema["type"] if isinstance(schema["type"], list) else [schema["type"]]
        if not any(_TYPES[kind](instance) for kind in kinds):
            raise ContractError(f"{path}: expected {'/'.join(kinds)}, got {type(instance).__name__}")
    if "pattern" in schema and isinstance(instance, str) and not re.search(schema["pattern"], instance):
        raise ContractError(f"{path}: {instance!r} does not match {schema['pattern']}")
    if isinstance(instance, dict) and ("properties" in schema or "additionalProperties" in schema):
        properties = schema.get("properties", {})
        if not partial:
            for name in schema.get("required", []):
                if name not in instance:
                    raise ContractError(f"{path}: missing {name!r}")
        extra = schema.get("additionalProperties", True)
        for name, value in instance.items():
            if name in properties:
                validate(value, properties[name], owner, f"{path}.{name}")
            elif extra is False:
                raise ContractError(f"{path}: unexpected {name!r}")
            elif isinstance(extra, dict):
                validate(value, extra, owner, f"{path}.{name}")
    if isinstance(instance, list):
        if len(instance) < schema.get("minItems", 0) or len(instance) > schema.get("maxItems", len(instance)):
            raise ContractError(f"{path}: {len(instance)} items")
        for index, value in enumerate(instance):
            if index < len(schema.get("prefixItems", [])):
                validate(value, schema["prefixItems"][index], owner, f"{path}[{index}]")
            elif "items" in schema:
                validate(value, schema["items"], owner, f"{path}[{index}]")


def validate_definition(qualified: str, body, contracts: Registry | None = None) -> None:
    """Validate `body` against `<namespace>.<Definition>`."""
    contracts = contracts or registry()
    owner, _ = contracts.definition(qualified)
    name = qualified.partition(".")[2]
    validate(body, {"$ref": f"#/$defs/{name}"}, owner, qualified)


#: The events catalog: the definitions in `shared/contracts/events/events.schema.json`
#: whose properties name every Socket.IO event and its payload.
EVENT_CATALOGS = ("ServerEvents", "ClientEvents")


def validate_event(event: str, args: tuple, catalog: str = "ServerEvents", contracts: Registry | None = None) -> None:
    """Validate one Socket.IO emit, `emit(event, *args)`, against the events catalog.

    An event outside the catalog fails, and so does more than one argument: a
    payload is one value, or none (`null` in the catalog).
    """
    contracts = contracts or registry()
    owner = contracts["events"]
    events = owner.defs[catalog]["properties"]
    if event not in events:
        raise ContractError(f"{event!r} is not in the events catalog ({catalog})")
    if len(args) > 1:
        raise ContractError(f"{event}: {len(args)} arguments; an event carries one payload or none")
    validate(args[0] if args else None, events[event], owner, f"events.{event}")

