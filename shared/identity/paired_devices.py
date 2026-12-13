"""Station operations for revocable pairing and TV credentials."""

from shared.database import instance_db
from shared.identity.hardening import SCOPE_LIBRARY_WRITE


def can_manage(context: dict | None, user_id: str | None) -> bool:
    """A signed-in account credential or full app pairing can manage its own devices."""
    return bool(
        user_id and context and context.get("user_id") == user_id
        and context.get("kind") in {"session", "paired_device"}
        and SCOPE_LIBRARY_WRITE in context["scopes"]
    )


def _paired_session_ids(user_id: str | None) -> set[str]:
    db = instance_db()
    pairing_ids = {
        record["auth_token_id"]
        for record in db.list_pairing_sessions(user_id=user_id)
        if record.get("status") == "completed" and record.get("auth_token_id")
    }
    return pairing_ids | db.list_tv_auth_session_ids(user_id)


def list_devices(user_id: str | None) -> list[dict]:
    db = instance_db()
    signed_in = _paired_session_ids(user_id)
    return [
        record for record in db.list_auth_tokens(kind="paired_device", user_id=user_id)
        + [row for row in db.list_auth_tokens(kind="session", user_id=user_id) if row["id"] in signed_in]
        if record.get("revoked_at") is None
    ]


def revoke_device(user_id: str | None, token_id: str, *, legacy: bool = False) -> tuple[dict | None, bool]:
    db = instance_db()
    record = db.get_auth_token(token_id)
    if record is None:
        return None, False
    owner = record.get("user_id")
    # The legacy route also supports owner credentials from before accounts existed.
    if owner != user_id and (not legacy or (owner and user_id)):
        return None, False
    if record["kind"] != "paired_device" and (
        record["kind"] != "session" or token_id not in _paired_session_ids(user_id)
    ):
        return None, False
    if record.get("revoked_at") is not None:
        return record, False
    db.revoke_auth_token(token_id)
    return db.get_auth_token(token_id) or record, True
