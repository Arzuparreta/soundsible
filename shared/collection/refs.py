"""Translate persisted collection IDs at the edge of the public contract."""

from shared.refs import Ref, opaque, unpack

_ESCAPE = "~"


def item_ref(item_id: str) -> Ref | None:
    """Use canonical IDs directly and escape legacy IDs that need it."""
    return _storage_ref("item", item_id)


def file_ref(file_id: str) -> Ref | None:
    """The particular file selected from the account's catalogue."""
    return _storage_ref("file", file_id)


def _storage_ref(kind: str, ident: str) -> Ref | None:
    if not ident:
        return None
    if not ident.startswith(_ESCAPE):
        try:
            return Ref(kind, ident)
        except ValueError:
            pass
    try:
        return Ref(kind, _ESCAPE + opaque(ident))
    except ValueError:
        return None


def item_id_from_ref(ident: str) -> str | None:
    """Decode an item Ref's ID. Reject malformed or noncanonical escapes."""
    return storage_id_from_ref("item", ident)


def storage_id_from_ref(kind: str, ident: str) -> str | None:
    if not ident.startswith(_ESCAPE):
        return ident
    try:
        parts = unpack(ident[1:])
    except ValueError:
        return None
    if len(parts) != 1 or not isinstance(parts[0], str):
        return None
    ref = _storage_ref(kind, parts[0])
    return parts[0] if ref and ref.id == ident else None
