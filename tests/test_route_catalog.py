"""The route catalog (`shared/contracts/routes.json`): every route declared, every
lagging client's route public, every consumer list current."""

import pytest

from scripts import route_catalog


@pytest.fixture(scope="module")
def routes():
    from shared.api import app

    return route_catalog.engine_routes(app)


def test_the_catalog_matches_the_engine_and_its_clients(routes):
    found = route_catalog.consumers(routes, route_catalog.client_paths())
    assert route_catalog.problems(route_catalog.load(), routes, found) == []


def test_the_catalog_is_written_one_route_per_line():
    text = route_catalog.CATALOG.read_text(encoding="utf-8")
    assert route_catalog.dump(route_catalog.load()) == text, "python scripts/route_catalog.py --write"


@pytest.mark.parametrize("source, path", [
    ("request('/api/library/playlists')", "/api/library/playlists"),
    ("`/api/library/playlists/${encodeURIComponent(name)}/tracks`", "/api/library/playlists/*/tracks"),
    ("`/api/pairing/sessions/${encodeURIComponent(id)}/${active ? 'display-open' : 'display-close'}`",
     "/api/pairing/sessions/*/*"),
    ("`/api/library/albums${albumQuery(params)}`", "/api/library/albums*"),
    ('"/api/library/saved?t=" + now', "/api/library/saved"),
    ('"$base/api/car/items/$id"', "/api/car/items/*"),
    ('"/api/static/stream/" + id', "/api/static/stream/"),
    ('"/api/car/items/\\(encoded)"', "/api/car/items/*"),
    ('format!("/api/pairing/sessions/{session_id}/cancel")', "/api/pairing/sessions/*/cancel"),
])
def test_paths_are_read_in_every_client_language(source, path):
    assert route_catalog.paths_in(source) == {path}


@pytest.mark.parametrize("source", ["`/api/${path}`", "'/api/'", '"/api/$path"'])
def test_a_path_that_names_no_route_is_ignored(source):
    assert route_catalog.paths_in(source) == set()


@pytest.mark.parametrize("path, rule, called", [
    ("/api/static/stream/", "/api/static/stream/<track_id>", True),
    ("/api/library/tracks/*", "/api/library/tracks/<track_id>", True),
    ("/api/classic/*", "/api/classic/home", True),
    ("/api/components/*/*", "/api/components/<component_id>/install", True),
    ("/api/car/items/*", "/api/car/items/<path:item_id>", True),
    ("/api/library/playlists", "/api/library/playlists/<path:name>", False),
    ("/api/auth/state", "/api/auth/login", False),
])
def test_a_client_path_calls_the_rules_it_can_reach(path, rule, called):
    assert route_catalog.calls(path, rule, route_catalog._rule_pattern(rule)) is called


def _catalog(**entry):
    return {"routes": {"GET /api/x": {"channel": "pages", "audience": "web", "fate": "keep", "consumers": [], **entry}}}


def test_a_route_a_lagging_client_calls_must_be_public():
    found = {"GET /api/x": ["android", "web"]}
    problems = route_catalog.problems(_catalog(consumers=["android", "web"]), {"GET /api/x": "m"}, found)
    assert problems == ["GET /api/x: called by android, which ship apart from the engine, so it must be public"]


def test_an_undeclared_route_and_a_dead_declaration_are_both_reported():
    problems = route_catalog.problems(_catalog(), {"GET /api/y": "m"}, {"GET /api/y": []})
    assert any("GET /api/y: served but not declared" in line for line in problems)
    assert any("GET /api/x: declared but not served" in line for line in problems)


def test_a_replaced_route_names_a_declared_replacement():
    problems = route_catalog.problems(_catalog(fate="replaced"), {"GET /api/x": "m"}, {"GET /api/x": []})
    assert problems == ["GET /api/x: a replaced route names its replacement in replaced_by, and only then"]


def test_a_versioned_path_is_public_and_names_no_provider():
    catalog = {"routes": {"GET /api/v1/deezer/x": {"channel": "pages", "audience": "web", "fate": "keep", "consumers": []}}}
    problems = route_catalog.problems(catalog, {"GET /api/v1/deezer/x": "m"}, {"GET /api/v1/deezer/x": []})
    assert problems == ["GET /api/v1/deezer/x: everything under a contract major is public",
                        "GET /api/v1/deezer/x: a versioned path names a provider (deezer)"]
