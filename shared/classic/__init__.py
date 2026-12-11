"""Soundsible Classic first-party component registration and store helpers."""

from __future__ import annotations

from pathlib import Path

from shared import components, refs
from shared.classic.catalogue import catalogue_db_path, close_catalogue_store
from shared.classic.library import close_classic_library_stores
from shared.classic.traces import trace_log_path


def _classic_blueprints():
    from shared.classic.routes import classic_bp

    return [classic_bp]


def _classic_data_paths() -> list[Path]:
    return [catalogue_db_path(), trace_log_path()]


def _close_classic_stores() -> None:
    close_catalogue_store()
    close_classic_library_stores()


def register_classic_component() -> components.ComponentSpec:
    """Register `soundsible-classic` with the base component registry."""
    refs.register_kinds(components.CLASSIC_COMPONENT, "composer", "work", "recording", "performer")
    return components.register_component(
        components.ComponentSpec(
            id=components.CLASSIC_COMPONENT,
            name="Soundsible Classic",
            description="Classical repertoire browser: composers, canonical work trees, multiple interpretations, and /classic/ web app.",
            required=False,
            web_path="/classic/",
            api_prefix="/api/classic",
            blueprints=_classic_blueprints,
            data_paths_fn=_classic_data_paths,
            close_stores_fn=_close_classic_stores,
            capabilities=("classic",),
        )
    )


#: What `shared.components.register_products` calls.
register = register_classic_component
