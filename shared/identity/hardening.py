"""
Security hardening helpers for LAN/Tailscale deployments.
"""

from __future__ import annotations

import os
import time
import threading
import hashlib
import logging
from functools import wraps
from typing import Iterable, Optional

from flask import g, jsonify, request

from shared.database import instance_db
from shared.runtime import get_runtime_config
from shared.identity.security import is_trusted_request, request_rate_limit_key

logger = logging.getLogger(__name__)

SCOPE_LIBRARY_READ = "library:read"
SCOPE_PLAYBACK_CONTROL = "playback:control"
SCOPE_DOWNLOAD_ADD = "download:add"
SCOPE_LIBRARY_WRITE = "library:write"
SCOPE_ADMIN_CONFIG = "admin:config"
SCOPE_ADMIN_DANGEROUS = "admin:dangerous"
# Machine-level settings: music folder, storage backend, downloader tuning,
# accounts. `admin:config` stays what a member needs for their own preferences.
SCOPE_ADMIN_INSTANCE = "admin:instance"
SCOPE_DOWNLOADER_CONFIG = "download:configure"
DOWNLOADER_CONFIG_SCOPES = (SCOPE_ADMIN_INSTANCE, SCOPE_DOWNLOADER_CONFIG)

ALL_SCOPES = {
    SCOPE_LIBRARY_READ,
    SCOPE_PLAYBACK_CONTROL,
    SCOPE_DOWNLOAD_ADD,
    SCOPE_LIBRARY_WRITE,
    SCOPE_ADMIN_CONFIG,
    SCOPE_ADMIN_DANGEROUS,
    SCOPE_ADMIN_INSTANCE,
    SCOPE_DOWNLOADER_CONFIG,
}

LEGACY_AGENT_SCOPES = {
    SCOPE_LIBRARY_READ,
    SCOPE_PLAYBACK_CONTROL,
    SCOPE_DOWNLOAD_ADD,
}


def _db():
    """Accounts and credentials live in the instance database, never a user's."""
    return instance_db()


def _hash_token(token: str) -> str:
    return hashlib.sha256(token.encode("utf-8")).hexdigest()


def _request_session_token() -> str:
    from shared.identity.users import SESSION_COOKIE_NAME

    return (request.cookies.get(SESSION_COOKIE_NAME) or "").strip()


def _read_admin_token() -> str:
    return (os.getenv("SOUNDSIBLE_ADMIN_TOKEN") or "").strip()


def set_session_cookie(response, token: str):
    """Give the browser its session, for as long as the session itself lasts."""
    from shared.identity.users import SESSION_COOKIE_NAME, SESSION_TTL_DAYS

    response.set_cookie(
        SESSION_COOKIE_NAME,
        token,
        max_age=SESSION_TTL_DAYS * 24 * 3600,
        httponly=True,
        samesite="Lax",
        # Only pin to HTTPS when the request actually arrived over it — most
        # instances are plain HTTP on a LAN or Tailscale address.
        secure=bool(request.is_secure),
        path="/",
    )
    return response


def _request_supplied_admin_token() -> str:
    auth = (request.headers.get("Authorization") or "").strip()
    if auth.lower().startswith("bearer "):
        return auth[7:].strip()
    return (request.headers.get("X-Soundsible-Admin-Token") or "").strip()


def _request_supplied_agent_token() -> str:
    auth = (request.headers.get("Authorization") or "").strip()
    if auth.lower().startswith("bearer "):
        return auth[7:].strip()
    return (request.headers.get("X-Soundsible-Agent-Token") or "").strip()


def _request_supplied_token() -> str:
    for candidate in (
        _request_supplied_admin_token(),
        _request_supplied_agent_token(),
    ):
        if candidate:
            return candidate
    return ""


def _normalize_scope_list(scopes: Optional[Iterable[str]]) -> set[str]:
    return {str(scope).strip() for scope in (scopes or []) if str(scope).strip()}


def _legacy_trusted_network_allowed() -> bool:
    """Trusted-LAN-as-owner compatibility.

    Only survives while the instance needs no login (one account, no password).
    As soon as a second person exists, a LAN address proves nothing about who
    is calling, so the compatibility path shuts off.
    """
    from shared.identity.users import instance_requires_login

    if instance_requires_login():
        return False
    runtime = get_runtime_config()
    return bool(runtime.advanced_mode)


def _resolve_owner_user_id() -> Optional[str]:
    """Identity behind credentials that predate accounts (desktop owner token)."""
    from shared.identity.users import get_admin_user

    admin = get_admin_user()
    return admin["id"] if admin else None


def _legacy_agent_context(record: dict) -> dict:
    return {
        "source": "legacy_agent_token",
        "kind": "agent",
        "scopes": set(LEGACY_AGENT_SCOPES),
        "record": {k: v for k, v in record.items() if k != "token_hash"},
    }


def _context_from_stored_token(record: dict) -> Optional[dict]:
    kind = record.get("kind") or "agent"
    context = {
        "source": "auth_token",
        "kind": kind,
        "scopes": _normalize_scope_list(record.get("scopes")),
        "record": {k: v for k, v in record.items() if k != "token_hash"},
        "user_id": record.get("user_id") or None,
    }
    if context["user_id"]:
        return context

    # Only the desktop owner token may borrow the admin's identity: it lives in
    # a 0600 file on the machine itself, so holding it already implies control
    # of the box. An `agent` or `paired_device` row without a user_id predates
    # accounts and belongs to nobody — treating it as the admin would let any
    # member mint a credential that reads someone else's library.
    if kind == "owner":
        context["user_id"] = _resolve_owner_user_id()
        return context

    logger.warning(
        "Rejecting %s token %s: no account attached.",
        kind,
        str(record.get("id"))[:8],
    )
    return None


#: How stale `last_used_at` may get before it is worth a write. This column is a
#: "seen recently" indicator, not an audit log, and a minute is invisible in
#: every surface that shows it.
AUTH_TOUCH_THROTTLE_SEC = 60


def _touch_auth_token(record: dict) -> None:
    """Record that a credential was used — at most once a minute.

    Every authenticated request used to take a SQLite *write*, and an audio
    stream is not one request: seeking through a track is a burst of Range
    requests, each of which took the write lock on the same connection-per-
    greenlet the rest of the app is trying to read through.
    """
    from datetime import datetime, timezone

    seen = record.get("last_used_at")
    if seen:
        try:
            stamp = datetime.fromisoformat(str(seen).replace(" ", "T"))
            if stamp.tzinfo is None:
                # SQLite's CURRENT_TIMESTAMP is UTC without a marker.
                stamp = stamp.replace(tzinfo=timezone.utc)
            if (datetime.now(timezone.utc) - stamp).total_seconds() < AUTH_TOUCH_THROTTLE_SEC:
                return
        except (TypeError, ValueError):
            # An unreadable stamp is a reason to write a good one, not to skip.
            pass
    _db().touch_auth_token(record["id"])


_NOT_RESOLVED = object()


def get_request_auth_context(*, allow_trusted_network: bool = False) -> Optional[dict]:
    """Who this request authenticates as, or ``None``.

    The credential it carries is looked up once per request. The trusted-network
    owner, which needs no credential, is only ever added for callers that pass
    ``allow_trusted_network``: the agent and pairing routes ask without it and
    must not inherit it from an earlier caller in the same request.
    """
    context = getattr(g, "_soundsible_credential_context", _NOT_RESOLVED)
    if context is _NOT_RESOLVED:
        context = _credential_context()
        if context and context.get("user_id"):
            account = _db().get_user_row(context["user_id"])
            if account and account.get("disabled_at"):
                # Disabled accounts cannot use existing credentials.
                context = None
            elif SCOPE_DOWNLOADER_CONFIG in context["scopes"]:
                from shared.identity.users import ROLE_ADMIN

                # Pairing grants this scope to admins. A later role change
                # withdraws the privilege from any still-paired device.
                if not account or account.get("role") != ROLE_ADMIN:
                    context["scopes"].discard(SCOPE_DOWNLOADER_CONFIG)
        g._soundsible_credential_context = context
    if context is None and allow_trusted_network:
        return _trusted_network_context()
    return context


def _trusted_network_context() -> Optional[dict]:
    context = getattr(g, "_soundsible_trusted_network_context", _NOT_RESOLVED)
    if context is _NOT_RESOLVED:
        context = None
        if _legacy_trusted_network_allowed() and not _read_admin_token() and is_trusted_request():
            context = {
                "source": "legacy_trusted_network",
                "kind": "owner",
                "scopes": set(ALL_SCOPES),
                "record": {"name": "trusted-network-compat"},
                "user_id": _resolve_owner_user_id(),
            }
        g._soundsible_trusted_network_context = context
    return context


def _credential_context() -> Optional[dict]:
    context = None

    session_token = _request_session_token()
    if session_token:
        record = _db().get_auth_token_by_hash(_hash_token(session_token))
        if record and record.get("kind") == "session" and record.get("user_id"):
            _touch_auth_token(record)
            context = {
                "source": "session",
                "kind": "session",
                "scopes": _normalize_scope_list(record.get("scopes")),
                "record": {k: v for k, v in record.items() if k != "token_hash"},
                "user_id": record["user_id"],
            }

    token = _request_supplied_token() if context is None else ""
    if token:
        token_hash = _hash_token(token)
        record = _db().get_auth_token_by_hash(token_hash)
        if record:
            _touch_auth_token(record)
            context = _context_from_stored_token(record)
        elif has_valid_admin_token():
            context = {
                "source": "legacy_admin_env",
                "kind": "owner",
                "scopes": set(ALL_SCOPES),
                "record": {"name": "legacy-admin-env"},
                "user_id": _resolve_owner_user_id(),
            }
        else:
            legacy_agent = _db().get_agent_token_by_hash(token_hash)
            if legacy_agent:
                # The legacy `agent_tokens` table predates accounts, so its rows
                # name nobody. They stay usable while the instance still has a
                # single account; once several people share it, an unattributed
                # credential must not pick one of them.
                from shared.identity.users import instance_requires_login

                if instance_requires_login():
                    logger.warning(
                        "Rejecting legacy agent token %s: no account attached.",
                        str(legacy_agent.get("id"))[:8],
                    )
                else:
                    _db().touch_agent_token(legacy_agent["id"])
                    context = _legacy_agent_context(legacy_agent)
                    context["user_id"] = _resolve_owner_user_id()

    if context is None:
        context = _media_key_context()
    return context


def _media_key_context() -> Optional[dict]:
    """A device's media key, honoured on the media channel and nowhere else.

    It grants no scope: the media routes need only an identity, and every
    scoped route refuses it.
    """
    from shared.identity import media_keys

    if not request.path.startswith(media_keys.MEDIA_PATH):
        return None
    user_id = media_keys.account_for(request.args.get(media_keys.QUERY_PARAMETER))
    if not user_id:
        return None
    return {
        "source": "media_key",
        "kind": "media",
        "scopes": set(),
        "record": {"name": "media-key"},
        "user_id": user_id,
    }


def current_user_id_from_request() -> Optional[str]:
    """User behind this request, from whichever credential authenticated it."""
    context = get_request_auth_context(allow_trusted_network=True)
    return (context or {}).get("user_id")


def current_user() -> Optional[dict]:
    """Public account record for the requesting user, or ``None``."""
    from shared.identity.users import get_user

    user_id = current_user_id_from_request()
    return get_user(user_id) if user_id else None


def request_is_admin_user() -> bool:
    """Whether the caller may change machine-level settings and accounts."""
    return request_has_scopes(SCOPE_ADMIN_INSTANCE, allow_trusted_network=True)


def request_has_scopes(*required_scopes: str, allow_trusted_network: bool = False) -> bool:
    context = get_request_auth_context(allow_trusted_network=allow_trusted_network)
    if not context:
        return False
    if context.get("kind") == "owner":
        return True
    required = _normalize_scope_list(required_scopes)
    return required.issubset(_normalize_scope_list(context.get("scopes")))


def request_account_scopes() -> set[str]:
    """Scopes for the account bound by the identity gate on contract reads."""
    context = get_request_auth_context(allow_trusted_network=True)
    if context:
        return set(ALL_SCOPES) if context.get("kind") == "owner" else _normalize_scope_list(context.get("scopes"))
    # The identity gate only binds this account without credentials when it
    # is the sole passwordless one. Leave privileged routes on require_scope.
    return {SCOPE_LIBRARY_READ} if g.get("request_user_id") else set()


def require_library_read(fn):
    @wraps(fn)
    def wrapped(*args, **kwargs):
        if SCOPE_LIBRARY_READ in request_account_scopes():
            return fn(*args, **kwargs)
        return jsonify(error="Library read scope required", required_scopes=[SCOPE_LIBRARY_READ]), 403

    return wrapped


def has_valid_admin_token() -> bool:
    configured = _read_admin_token()
    if not configured:
        return False
    return _request_supplied_admin_token() == configured


def require_scope(*required_scopes: str, allow_trusted_network: bool = False):
    required = _normalize_scope_list(required_scopes)

    def decorator(fn):
        @wraps(fn)
        def wrapped(*args, **kwargs):
            context = get_request_auth_context(allow_trusted_network=allow_trusted_network)
            if context:
                if context.get("kind") == "owner" or required.issubset(_normalize_scope_list(context.get("scopes"))):
                    return fn(*args, **kwargs)
                return jsonify({"error": "Insufficient token scope", "required_scopes": sorted(required)}), 403
            msg = (
                "Admin token required."
                if _read_admin_token()
                else "Authentication required."
            )
            return jsonify({"error": msg, "required_scopes": sorted(required)}), 403

        return wrapped

    return decorator


def require_any_scope(*acceptable_scopes: str, allow_trusted_network: bool = False):
    """Token must include at least one of the given scopes (owner always allowed)."""
    acceptable = _normalize_scope_list(acceptable_scopes)

    def decorator(fn):
        @wraps(fn)
        def wrapped(*args, **kwargs):
            context = get_request_auth_context(allow_trusted_network=allow_trusted_network)
            if context:
                if context.get("kind") == "owner":
                    return fn(*args, **kwargs)
                have = _normalize_scope_list(context.get("scopes"))
                if have.intersection(acceptable):
                    return fn(*args, **kwargs)
                return jsonify(
                    {
                        "error": "Insufficient token scope",
                        "required_any_of": sorted(acceptable),
                    }
                ), 403
            msg = (
                "Admin token required."
                if _read_admin_token()
                else "Authentication required."
            )
            return jsonify({"error": msg, "required_any_of": sorted(acceptable)}), 403

        return wrapped

    return decorator


def require_admin(*, allow_trusted_network: bool = True):
    return require_scope(SCOPE_ADMIN_CONFIG, allow_trusted_network=allow_trusted_network)


def require_instance_admin(*, allow_trusted_network: bool = True):
    """Guard machine-level settings and account management.

    Members hold ``admin:config`` for their own preferences; only an admin
    holds ``admin:instance``.
    """
    return require_scope(SCOPE_ADMIN_INSTANCE, allow_trusted_network=allow_trusted_network)


#: Keys tracked before the limiter sweeps elapsed windows. Keys are
#: ``action:ip``, so this is roughly (decorated actions) × (recent clients).
_RATE_LIMIT_MAX_KEYS = 2048


class _WindowRateLimiter:
    def __init__(self) -> None:
        self._lock = threading.Lock()
        # key -> (window_sec, hit timestamps). The window is kept per key because
        # actions are decorated with different ones, and pruning with the wrong
        # window would drop a live entry and hand that client a fresh budget.
        self._events: dict[str, tuple[int, list[float]]] = {}

    def allow(self, key: str, limit: int, window_sec: int) -> bool:
        now = time.time()
        with self._lock:
            _, previous = self._events.get(key, (window_sec, []))
            events = [t for t in previous if now - t < window_sec]
            allowed = len(events) < limit
            if allowed:
                events.append(now)
            self._events[key] = (window_sec, events)
            if len(self._events) > _RATE_LIMIT_MAX_KEYS:
                self._prune(now)
            return allowed

    def _prune(self, now: float) -> None:
        """Drop keys whose own window has elapsed.

        Without this, one entry per (action, client IP) lived for the process
        lifetime — a slow leak on any station facing more than a handful of
        clients. Callers hold the lock.
        """
        for stale in [
            key
            for key, (window_sec, events) in self._events.items()
            if not events or now - events[-1] >= window_sec
        ]:
            self._events.pop(stale, None)


_rate_limiter = _WindowRateLimiter()


def _reset_rate_limits_for_tests() -> None:
    """Forget every recorded hit. The limiter is process-global, and one test
    spending a budget must not decide the outcome of the next."""
    with _rate_limiter._lock:
        _rate_limiter._events.clear()


def rate_limit_allows(action: str, *, limit: int, window_sec: int) -> bool:
    """The limiter without the response.

    `rate_limit` answers a refusal in the JSON shape `/api/` speaks. Surfaces
    with their own error document — the Subsonic one — ask this instead and
    write the refusal themselves.
    """
    return _rate_limiter.allow(f"{action}:{request_rate_limit_key()}", limit, window_sec)


def rate_limit(action: str, *, limit: int, window_sec: int):
    def decorator(fn):
        @wraps(fn)
        def wrapped(*args, **kwargs):
            if rate_limit_allows(action, limit=limit, window_sec=window_sec):
                return fn(*args, **kwargs)
            return jsonify({"error": "Too many requests"}), 429

        return wrapped

    return decorator


def apply_security_headers(resp):
    """
    Baseline security headers safe for LAN/Tailscale app delivery.
    """
    resp.headers.setdefault("X-Content-Type-Options", "nosniff")
    resp.headers.setdefault("X-Frame-Options", "DENY")
    resp.headers.setdefault("Referrer-Policy", "strict-origin-when-cross-origin")
    resp.headers.setdefault(
        "Content-Security-Policy",
        "default-src 'self'; base-uri 'self'; frame-ancestors 'none'; "
        # `data:` media is the silent one-sample clip the player pushes through
        # each audio element inside the first user gesture. Browsers unlock
        # playback per element, so the deck that will carry the *next* track has
        # to be unlocked before it is asked to play one from a media event that
        # no longer counts as a gesture. Inert content, and it must not depend on
        # the network — an unlock that fails when the station is unreachable is
        # an unlock that fails in a car.
        "img-src 'self' data: https:; media-src 'self' data: https:; "
        "style-src 'self' 'unsafe-inline' https:; font-src 'self' data: https:; "
        "script-src 'self' 'unsafe-inline'; "
        "connect-src 'self' http: https: ws: wss:;",
    )
    return resp
