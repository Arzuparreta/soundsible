"""Which modules may import which.

`shared/api/__init__.py` is the Flask application, and importing *any* module
in the `shared.api` package runs it first. Services that reached into it for
the download pump, the user cores or the socket — and route modules that
borrowed each other's private helpers — are what made every blueprint defer
its imports to dodge the cycle. These checks keep that from growing back. They
read the source, so imports deferred inside functions count too, and relative
imports are resolved before they are judged.
"""

import ast
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
#: The base engine's route modules and Soundsible's (`shared/main/routes/`).
#: Both are part of the application: they are what it mounts.
ROUTE_PACKAGES = ("shared.api.routes", "shared.main.routes")

#: Starting the engine is the one reason to import the application.
ENTRY_POINTS = {
    "run.py": {"api_observer"},
    "shared/engine_start.py": {"start_api"},
    "shared/container_entrypoint.py": {"start_api"},
    "shared/desktop_engine_entry.py": {"start_api"},
}

#: One blueprint, `discovery_bp`, split across files that share its helpers.
DISCOVERY_FILES = {
    "auto_mode", "discovery", "discovery_bp", "discovery_common",
    "discovery_feed", "discovery_graph", "podcasts_directory",
}


def _sources():
    for base in ("shared", "player", "setup_tool"):
        yield from sorted((ROOT / base).rglob("*.py"))
    yield ROOT / "run.py"
    yield ROOT / "soundsible_engine.py"


def _package_of(rel: str) -> list[str]:
    """The package a relative import in `rel` starts from."""
    parts = rel[:-3].split("/")
    return parts[:-1]  # `pkg/__init__.py` -> pkg, `pkg/mod.py` -> pkg


def _imports(rel: str, tree: ast.AST):
    """`(line, module, name, bound)` for every import, relative ones resolved.

    `bound` is the local name the import creates (its `as` name if any).
    """
    package = _package_of(rel)
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            for alias in node.names:
                yield node.lineno, alias.name, None, alias.asname or alias.name.split(".")[0]
        elif isinstance(node, ast.ImportFrom):
            if node.level:
                base = package[: len(package) - (node.level - 1)]
                module = ".".join(base + ([node.module] if node.module else []))
            else:
                module = node.module or ""
            for alias in node.names:
                yield node.lineno, module, alias.name, alias.asname or alias.name


def _dotted(node: ast.AST) -> str | None:
    """`a.b.c` for an attribute chain on a plain name, else None."""
    parts = []
    while isinstance(node, ast.Attribute):
        parts.append(node.attr)
        node = node.value
    if not isinstance(node, ast.Name):
        return None
    return ".".join([node.id, *reversed(parts)])


def _is_api_package(module, name):
    full = f"{module}.{name}" if name else module
    return any(candidate == "shared.api" or candidate.startswith("shared.api.")
               for candidate in (module, full))


def _application_imports(rel: str, source: str) -> list[str]:
    if rel.startswith(("shared/api/", "shared/main/routes/")):
        return []
    allowed = ENTRY_POINTS.get(rel, set())
    return [
        f"{rel}:{line} imports {module}{'.' + name if name else ''}"
        for line, module, name, _ in _imports(rel, ast.parse(source))
        if _is_api_package(module, name) and not (module == "shared.api" and name in allowed)
    ]


def _blueprint_of(stem):
    return "discovery" if stem in DISCOVERY_FILES else stem


def _borrowed_privates(rel: str, source: str) -> list[str]:
    """Private names another blueprint's route module is reached for.

    Both spellings count: `from .catalog import _helper` and
    `from . import catalog` followed by `catalog._helper`.
    """
    stem = Path(rel).stem
    tree = ast.parse(source)
    foreign = {}  # local name -> another blueprint's route module
    offenders = []
    for line, module, name, bound in _imports(rel, tree):
        package = next((p for p in ROUTE_PACKAGES if module == p or module.startswith(p + ".")), None)
        if package is None:
            continue
        if module == package and name:
            target, imported = name, None  # from shared.main.routes import catalog [as c]
        elif name is None:
            target, imported = module[len(package) + 1:], None  # import shared.main.routes.catalog [as c]
        else:
            target, imported = module[len(package) + 1:], name  # from shared.main.routes.catalog import x
        if _blueprint_of(target) == _blueprint_of(stem):
            continue
        if imported is None:
            # Bare `import shared.main.routes.catalog` binds `shared`; its
            # dotted uses are checked below instead.
            if bound != "shared":
                foreign[bound] = target
        elif imported.startswith("_"):
            offenders.append(f"{rel}:{line} imports {target}.{imported}")
    for node in ast.walk(tree):
        if not isinstance(node, ast.Attribute) or not node.attr.startswith("_"):
            continue
        owner = _dotted(node.value)
        if owner in foreign:
            offenders.append(f"{rel}:{node.lineno} uses {foreign[owner]}.{node.attr}")
        elif owner and owner.startswith(ROUTE_PACKAGES) and owner.count(".") == 3:
            target = owner.split(".")[3]
            if _blueprint_of(target) != _blueprint_of(stem):
                offenders.append(f"{rel}:{node.lineno} uses {target}.{node.attr}")
    return offenders


def test_only_entry_points_import_the_application():
    offenders = []
    for path in _sources():
        rel = path.relative_to(ROOT).as_posix()
        offenders += _application_imports(rel, path.read_text(encoding="utf-8"))
    assert offenders == []


def test_blueprints_do_not_borrow_each_others_private_helpers():
    offenders = []
    for path in [*sorted((ROOT / "shared" / "api" / "routes").glob("*.py")),
                 *sorted((ROOT / "shared" / "main" / "routes").glob("*.py"))]:
        offenders += _borrowed_privates(path.relative_to(ROOT).as_posix(), path.read_text(encoding="utf-8"))
    assert offenders == []


@pytest.mark.parametrize("rel, source", [
    ("shared/media/loudness/service.py", "from shared.api import socketio"),
    ("shared/media/loudness/service.py", "def f():\n    import shared.api as api"),
    ("shared/media/loudness/service.py", "from shared import api"),
    ("shared/library_scan.py", "from .api import app"),
    ("shared/library_scan.py", "from . import api"),
    ("shared/dj_session.py", "from .api.routes.playback import x"),
    ("run.py", "from shared.api import socketio"),
])
def test_the_application_guard_sees_every_spelling(rel, source):
    assert _application_imports(rel, source)


@pytest.mark.parametrize("source", [
    "from shared.main.routes.catalog import _helper",
    "from .catalog import _helper",
    "from . import catalog\ncatalog._helper()",
    "from shared.main.routes import catalog\ncatalog._helper()",
    "import shared.main.routes.catalog as c\nc._helper()",
    "from . import catalog as c\nc._helper()",
    "from shared.main.routes import catalog as c\nc._helper()",
    "import shared.main.routes.catalog\nshared.main.routes.catalog._helper()",
    "from shared.api.routes.playback import _helper",
])
def test_the_blueprint_guard_sees_every_spelling(source):
    assert _borrowed_privates("shared/main/routes/library.py", source)


def test_the_blueprint_guard_allows_one_blueprints_own_files():
    assert _borrowed_privates("shared/main/routes/discovery.py", "from .auto_mode import _helper") == []


#: Page builders (`shared/pages/` and each product's `pages/`) compose Pages
#: from services, and command handlers (`shared/commands/` and each product's
#: `commands.py`) carry out Commands with them. Transport calls both; they
#: never call transport, and no service calls them.
PAGE_PACKAGES = ("shared.pages", "shared.main.pages", "shared.classic.pages")
COMMAND_PACKAGES = ("shared.commands", "shared.main.commands", "shared.classic.commands")
#: What a command handler may take from the pages layer: the shapes, not the builders.
PAGE_MODEL = "shared.pages"
#: Who may import either: transport, and the product registration that installs them.
PAGE_CALLERS = ("shared/api/", "shared/main/routes/", "shared/classic/routes/")
PAGE_REGISTRARS = {"shared/main/__init__.py", "shared/classic/__init__.py"}
BASE_CONTEXTS = ("shared.identity", "shared.presence", "shared.media", "shared.acquisition", "shared.collection")
PRODUCT_CONTEXTS = ("shared.main.catalog", "shared.main.listening", "shared.main.podcasts",
                    "shared.main.live", "shared.main.collection")
# These adapters keep transport-specific code at the edge of their context.
CONTEXT_ADAPTERS = {
    "shared.identity.hardening": ("flask",),
    "shared.identity.security": ("flask",),
    "shared.presence.realtime": ("flask_socketio",),
    "shared.main.collection.library_serialization": ("flask",),
    "shared.main.collection.library_incremental": ("flask",),
}


def _in(module, packages):
    return any(module == package or module.startswith(package + ".") for package in packages)


def _page_layer_imports(rel: str, source: str) -> list[str]:
    module_of_file = rel[:-3].replace("/", ".").removesuffix(".__init__")
    offenders = []
    for line, module, name, _ in _imports(rel, ast.parse(source)):
        full = f"{module}.{name}" if name else module
        if _in(module_of_file, PAGE_PACKAGES + COMMAND_PACKAGES):
            if _in(module, ("flask",)) or _is_api_package(module, name) or _in(full, ROUTE_PACKAGES) \
                    or _in(module, ROUTE_PACKAGES):
                offenders.append(f"{rel}:{line} imports {full}")
            elif _in(module_of_file, COMMAND_PACKAGES) and _in(full, PAGE_PACKAGES) \
                    and not (full == PAGE_MODEL or module == PAGE_MODEL):
                offenders.append(f"{rel}:{line} imports {full}")
        elif rel.startswith(PAGE_CALLERS) or rel in PAGE_REGISTRARS:
            continue
        elif _in(module, PAGE_PACKAGES + COMMAND_PACKAGES) or _in(full, PAGE_PACKAGES + COMMAND_PACKAGES):
            offenders.append(f"{rel}:{line} imports {full}")
    return offenders


def test_pages_import_services_and_only_transport_imports_pages():
    offenders = []
    for path in _sources():
        rel = path.relative_to(ROOT).as_posix()
        offenders += _page_layer_imports(rel, path.read_text(encoding="utf-8"))
    assert offenders == []


def test_context_packages_keep_base_services_independent_of_products_and_transport():
    offenders = []
    for path in _sources():
        rel = path.relative_to(ROOT).as_posix()
        owner = rel[:-3].replace("/", ".")
        if not _in(owner, BASE_CONTEXTS + PRODUCT_CONTEXTS):
            continue
        for line, module, name, _ in _imports(rel, ast.parse(path.read_text(encoding="utf-8"))):
            full = f"{module}.{name}" if name else module
            forbidden = ("flask", "flask_socketio", "shared.api", "shared.main.routes", "shared.classic.routes")
            forbidden = tuple(package for package in forbidden if package not in CONTEXT_ADAPTERS.get(owner, ()))
            if _in(owner, BASE_CONTEXTS):
                forbidden += ("shared.main", "shared.classic")
            if _in(module, forbidden) or _in(full, forbidden):
                offenders.append(f"{rel}:{line} imports {full}")
    assert offenders == []


@pytest.mark.parametrize("rel, source", [
    ("shared/main/pages/search.py", "from flask import request"),
    ("shared/main/pages/search.py", "from shared.main.routes.catalog import catalog_search"),
    ("shared/main/pages/search.py", "from shared.main.routes import catalog"),
    ("shared/pages/__init__.py", "from shared.api.v1 import pages"),
    ("shared/main/catalog/profiles.py", "from shared.main.pages import cards"),
    ("shared/collection/items.py", "from shared import pages"),
    ("shared/main/commands.py", "from flask import request"),
    ("shared/main/commands.py", "from shared.main.pages import cards"),
    ("shared/commands/__init__.py", "from shared.api.v1 import commands"),
    ("shared/main/collection/saved_songs.py", "from shared import commands"),
    ("shared/main/collection/playlists.py", "from shared.main.commands import register"),
])
def test_the_page_guard_sees_every_spelling(rel, source):
    assert _page_layer_imports(rel, source)


def test_a_command_handler_may_build_with_the_page_model():
    assert _page_layer_imports("shared/main/commands.py", "from shared import commands, pages") == []
