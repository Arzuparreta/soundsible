"""Media keys: one per device credential, read-only access to audio and artwork (Q6).

Players that cannot attach a header — `AVPlayer`, a background download, a
car head unit, a cast receiver — fetch a plain URL. The key travels in that
URL as ``?key=`` and is accepted only by the media channel
(``/api/v1/media/…``): nowhere else does it identify anybody. It is bound to the
credential that minted it (a paired device, a session, an agent token) and
stops working the moment that credential is revoked or expires, or its account
is disabled. Minting again replaces the previous key of the same credential.

Every key starts with ``smk_`` so that :func:`redact` can find it anywhere —
log lines, telemetry, error text a client sent — without knowing where it came
from. The engine stores only a hash.
"""

from __future__ import annotations

import hashlib
import re
import secrets
from typing import Optional

PREFIX = "smk_"
QUERY_PARAMETER = "key"
MEDIA_PATH = "/api/v1/media/"
_KEY = re.compile(re.escape(PREFIX) + r"[A-Za-z0-9_-]+")
_REDACTED = PREFIX + "[redacted]"


def _hash(key: str) -> str:
    return hashlib.sha256(key.encode("utf-8")).hexdigest()


def mint(credential_id: str, user_id: str) -> str:
    """A new media key for ``credential_id``, replacing its previous one. Shown once."""
    from shared.database import instance_db

    key = PREFIX + secrets.token_urlsafe(32)
    instance_db().replace_media_key(credential_id, user_id, _hash(key))
    return key


def account_for(key: object) -> Optional[str]:
    """The account ``key`` reads for, or None when it is not a live media key."""
    from shared.database import instance_db

    if not isinstance(key, str) or not _KEY.fullmatch(key):
        return None
    return instance_db().media_key_user(_hash(key))


def redact(text: str) -> str:
    """``text`` with every media key replaced by a placeholder."""
    return _KEY.sub(_REDACTED, text) if PREFIX in text else text
