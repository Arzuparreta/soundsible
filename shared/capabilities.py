"""The capability vocabulary: which features a client may show controls for.

A capability is a named feature (``session.Capability`` in
``shared/contracts/api/session.schema.json`` is the vocabulary). Each
component, the base included, declares what it offers in its
``ComponentSpec.capabilities``. The handshake lists the capabilities of the
enabled products that the account's scopes allow, and a client shows a control
only for a listed capability it implements.
"""

from __future__ import annotations

from typing import Iterable

from shared import components
from shared.identity.hardening import (
    DOWNLOADER_CONFIG_SCOPES,
    SCOPE_ADMIN_INSTANCE,
    SCOPE_DOWNLOAD_ADD,
    SCOPE_LIBRARY_READ,
    SCOPE_LIBRARY_WRITE,
    SCOPE_PLAYBACK_CONTROL,
)

#: The scope each music and playback capability needs by default.
REQUIRED_SCOPE = {
    "paired_device_management": SCOPE_LIBRARY_WRITE,
    "remote": SCOPE_PLAYBACK_CONTROL,
    "downloads": SCOPE_DOWNLOAD_ADD,
    "playlist_editing": SCOPE_LIBRARY_WRITE,
    "playlist_duplication": SCOPE_LIBRARY_WRITE,
    "playlist_reordering": SCOPE_LIBRARY_WRITE,
    "playlist_artwork": SCOPE_LIBRARY_WRITE,
    "track_metadata_editing": SCOPE_LIBRARY_WRITE,
    "account_admin": SCOPE_ADMIN_INSTANCE,
    "library_maintenance": SCOPE_LIBRARY_WRITE,
    "library_migration": SCOPE_LIBRARY_WRITE,
}


def offered() -> list[str]:
    """Every capability the enabled components offer, the base's first."""
    names: list[str] = []
    for spec in components.enabled_specs():
        names.extend(name for name in spec.capabilities if name not in names)
    return names


def allowed(names: Iterable[str], scopes: set[str]) -> list[str]:
    """``names`` restricted to what ``scopes`` permit."""
    return [
        name for name in names
        if scopes.intersection(
            DOWNLOADER_CONFIG_SCOPES if name == "downloader_preferences"
            else (REQUIRED_SCOPE.get(name, SCOPE_LIBRARY_READ),)
        )
    ]
