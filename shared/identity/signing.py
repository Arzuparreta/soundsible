"""Ids the engine mints and must be able to trust when a client sends them back.

A Ref or media path that names something the engine will fetch from the
internet (a podcast enclosure, a remote picture) carries a signature over that
thing, so a client cannot make the engine fetch a URL of its choosing. The
signature is deterministic: the same URL always gives the same id, so a Ref
stays stable. The key is one per station, in its config directory.
"""

from __future__ import annotations

import hashlib
import hmac
import os
import secrets
import threading
from pathlib import Path

from shared.atomic_file import publish
from shared.file_revision import publication_lock
from shared.runtime import get_config_dir

_KEY_FILE = ".signing_key"
_KEY_BYTES = 32
_MAC_BYTES = 16
_keys: dict[Path, bytes] = {}
_lock = threading.Lock()


def _key() -> bytes:
    path = get_config_dir() / _KEY_FILE
    with _lock:
        key = _keys.get(path)
        if key is None:
            key = _read(path)
            if key is None:
                with publication_lock(path):
                    key = _read(path)
                    if key is None:
                        key = secrets.token_bytes(_KEY_BYTES)
                        publish(path, lambda handle: handle.write(key))
                        os.chmod(path, 0o600)
            _keys[path] = key
        return key


def _read(path: Path) -> bytes | None:
    try:
        raw = path.read_bytes()
    except FileNotFoundError:
        return None
    return raw if len(raw) == _KEY_BYTES else None


def sign(purpose: str, value: str) -> str:
    """A hex signature of ``value`` for ``purpose``; different purposes never verify each other."""
    message = purpose.encode("utf-8") + b"\0" + value.encode("utf-8")
    return hmac.new(_key(), message, hashlib.sha256).digest()[:_MAC_BYTES].hex()


def verify(purpose: str, value: str, signature: object) -> bool:
    return isinstance(signature, str) and hmac.compare_digest(sign(purpose, value), signature)
