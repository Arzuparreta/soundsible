"""References: the identity of anything a person can open, play, save or send.

A Ref is ``"<kind>:<id>"``. Every channel names things this way — Pages, Media,
Sync and Commands — and every client stores it as an opaque string: clients
compare Refs and send them back, they never take one apart.

Two rules keep a Ref stable and safe to put in a path:

- The id is made of URL-unreserved characters only (``A-Z a-z 0-9 . _ ~ -``),
  so a Ref needs no escaping in ``/api/v1/pages/<ref>`` or in a media URL.
  An identity that is not already such a string (a podcast enclosure, a
  catalog entity known by a provider's id and a name) is packed with
  :func:`opaque`. An id the engine must be able to trust when it comes back
  (one that names a URL the engine will fetch) is also signed
  (``shared/identity/signing.py``).
- No provider name appears in a Ref, not even inside an opaque payload. The
  adapter that mints one knows which provider its payload means, and a new
  payload layout gets a new leading version number.

The base declares the kinds every product shares. A product adds its own
(Classic adds ``composer``, ``work``, ``recording``, ``performer``) with
:func:`register_kinds` when its component registers.
"""

from __future__ import annotations

import base64
import binascii
import json
import re
from dataclasses import dataclass
from typing import Any

#: Kinds the base engine knows. ``item`` is a song or episode in a collection
#: (its ``item_id``); ``album``/``artist`` are collection entities;
#: ``catalog_track``/``catalog_album``/``catalog_artist`` are things known only
#: to the catalog (a Radio preview is a ``catalog_track``).
BASE_KINDS = (
    "item",
    "file",
    "album",
    "artist",
    "playlist",
    "show",
    "episode",
    "catalog_track",
    "catalog_album",
    "catalog_artist",
    "station",
    "download_job",
    "paired_device",
)

#: Long enough for a signed podcast enclosure URL, short enough for any path.
MAX_ID_LENGTH = 2048
_ID = re.compile(r"[A-Za-z0-9._~-]+")
_KIND = re.compile(r"[a-z][a-z0-9_]*")

_kinds: dict[str, str] = dict.fromkeys(BASE_KINDS, "base")


def register_kinds(owner: str, *kinds: str) -> None:
    """Declare the Ref kinds a product contributes.

    A kind belongs to one owner; registering it again for the same owner is a
    no-op, for another owner an error.
    """
    for kind in kinds:
        if not _KIND.fullmatch(kind):
            raise ValueError(f"Invalid Ref kind: {kind!r}")
        holder = _kinds.setdefault(kind, owner)
        if holder != owner:
            raise ValueError(f"Ref kind {kind!r} already belongs to {holder}")


def kinds() -> tuple[str, ...]:
    """Every kind currently known: the base's, then each product's."""
    return tuple(_kinds)


@dataclass(frozen=True)
class Ref:
    kind: str
    id: str

    def __post_init__(self) -> None:
        if self.kind not in _kinds:
            raise ValueError(f"Unknown Ref kind: {self.kind!r}")
        if len(self.id) > MAX_ID_LENGTH or not _ID.fullmatch(self.id):
            raise ValueError(f"Invalid {self.kind} Ref id")

    def __str__(self) -> str:
        return f"{self.kind}:{self.id}"

    @classmethod
    def parse(cls, text: Any) -> "Ref":
        """The Ref ``text`` names; ``ValueError`` for anything else."""
        if not isinstance(text, str):
            raise ValueError("A Ref is a string")
        kind, separator, ident = text.partition(":")
        if not separator:
            raise ValueError("A Ref is <kind>:<id>")
        return cls(kind, ident)


def opaque(*parts: Any) -> str:
    """Pack JSON-serialisable ``parts`` into a Ref id.

    Compact JSON in unpadded base64url: deterministic, so the same entity
    always gets the same Ref, and reversible with :func:`unpack` by the adapter
    that minted it.
    """
    text = json.dumps(list(parts), ensure_ascii=False, separators=(",", ":"))
    token = base64.urlsafe_b64encode(text.encode("utf-8")).rstrip(b"=").decode("ascii")
    if len(token) > MAX_ID_LENGTH:
        raise ValueError("Opaque Ref payload too long")
    return token


def unpack(token: str) -> list[Any]:
    """The parts :func:`opaque` packed; ``ValueError`` for anything else."""
    try:
        raw = base64.urlsafe_b64decode(token + "=" * (-len(token) % 4))
        parts = json.loads(raw.decode("utf-8"))
    except (binascii.Error, UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise ValueError("Not an opaque Ref id") from exc
    if not isinstance(parts, list):
        raise ValueError("Not an opaque Ref id")
    return parts
