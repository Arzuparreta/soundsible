"""The engine's three packages: the base (`shared/`, `player/`, `setup_tool/`),
Soundsible (`shared/main/`) and Soundsible Classic (`shared/classic/`).

The base imports no product: each product registers itself with
`shared.components` and hands its handlers to `shared.product_hooks`. Neither
product imports the other. Imports deferred inside functions count too.
"""

import ast
from pathlib import Path

from shared import components

ROOT = Path(__file__).resolve().parents[1]
PRODUCTS = {"shared.main": "main", "shared.classic": "classic"}

#: Base → Soundsible imports that remain, each with why. The list may only shrink.
REMAINING_BASE_TO_MAIN = {
    # `python run.py relay ...` installs Soundsible's relay; the command-line
    # entry point dispatches to it.
    ("run.py", "shared.main.live.relay_cli"),
}


def _sources():
    for base in ("shared", "player", "setup_tool"):
        yield from sorted(path for path in (ROOT / base).rglob("*.py") if "third_party" not in path.parts)
    yield ROOT / "run.py"


def _package(module: str) -> str:
    for prefix, package in PRODUCTS.items():
        if module == prefix or module.startswith(prefix + "."):
            return package
    return "base"


def _module_of(rel: str) -> str:
    dotted = rel[:-3].replace("/", ".")
    return dotted[: -len(".__init__")] if dotted.endswith(".__init__") else dotted


def _resolve(module: str) -> str:
    """The module an imported name lives in (`shared.main.lyrics.X` -> `shared.main.lyrics`)."""
    while "." in module:
        path = ROOT / module.replace(".", "/")
        if path.with_suffix(".py").is_file() or (path / "__init__.py").is_file():
            return module
        module = module.rsplit(".", 1)[0]
    return module


def _imports(rel: str, tree: ast.AST):
    parts = rel[:-3].split("/")[:-1]
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            for alias in node.names:
                yield alias.name
        elif isinstance(node, ast.ImportFrom):
            if node.level:
                base = parts[: len(parts) - (node.level - 1)]
                module = ".".join(base + ([node.module] if node.module else []))
            else:
                module = node.module or ""
            yield module
            for alias in node.names:
                yield f"{module}.{alias.name}"


def _crossings():
    found = set()
    for path in _sources():
        rel = path.relative_to(ROOT).as_posix()
        own = _package(_module_of(rel))
        for module in _imports(rel, ast.parse(path.read_text(encoding="utf-8"))):
            other = _package(module)
            if other != own and other != "base":
                found.add((rel, own, _resolve(module)))
    return found


def _is_source(module: str) -> bool:
    path = ROOT / module.replace(".", "/")
    return path.with_suffix(".py").is_file() or (path / "__init__.py").is_file()


def _users():
    """Each module, with the packages whose modules import it."""
    found = {}
    for path in _sources():
        rel = path.relative_to(ROOT).as_posix()
        own = _module_of(rel)
        for module in _imports(rel, ast.parse(path.read_text(encoding="utf-8"))):
            target = _resolve(module)
            if target != own:
                found.setdefault(target, set()).add(_package(own))
    return found


def test_the_base_imports_no_product_beyond_the_recorded_remainder():
    base_to_product = {(rel, module) for rel, own, module in _crossings() if own == "base"}
    assert base_to_product - REMAINING_BASE_TO_MAIN == set()
    assert REMAINING_BASE_TO_MAIN - base_to_product == set(), "an edge closed: remove it from the list"


def test_the_products_do_not_import_each_other():
    assert {(rel, module) for rel, own, module in _crossings() if own != "base"} == set()


def test_the_base_finds_each_product_only_by_its_registered_name():
    assert set(components.PRODUCT_MODULES.values()) == set(PRODUCTS)
    for module in components.PRODUCT_MODULES.values():
        assert (ROOT / module.replace(".", "/") / "__init__.py").is_file()


def test_a_base_module_only_one_product_uses_belongs_to_that_product():
    # The base is what both products, or the base itself, need. A module that
    # one product alone imports ships to people who never install that product.
    alone = {
        module: users.pop()
        for module, users in _users().items()
        if _package(module) == "base" and _is_source(module) and len(users) == 1 and users != {"base"}
    }
    assert alone == {}
