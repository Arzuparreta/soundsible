"""What a command answered, by idempotency key. This table lives in the instance database.

One part of `shared.database.DatabaseManager`; every method runs on the manager
and reaches SQLite through `self._get_connection()`. The rules (which answers
are kept, for how long) are `shared/commands/receipts.py`'s.
"""

import sqlite3
import time
from typing import Optional


class CommandReceipts:

    def claim_command_receipt(self, user_id: str, key: str, fingerprint: str, not_before: float,
                              abandoned_before: float) -> Optional[tuple[str, Optional[int], Optional[str]]]:
        """Claim ``key`` for a new attempt, or return the receipt already held for it.

        Receipts older than ``not_before``, and attempts still unsettled since
        ``abandoned_before``, are forgotten first. None means the key was free
        and is now claimed (status NULL); otherwise ``(fingerprint, status,
        body)`` of the receipt that holds it.
        """
        with self._get_connection() as conn:
            conn.execute("DELETE FROM command_receipts WHERE created_at < ? OR (status IS NULL AND created_at < ?)",
                         (not_before, abandoned_before))
            try:
                conn.execute(
                    "INSERT INTO command_receipts (user_id, idempotency_key, fingerprint, created_at) VALUES (?, ?, ?, ?)",
                    (user_id, key, fingerprint, time.time()),
                )
                return None
            except sqlite3.IntegrityError:
                row = conn.execute(
                    "SELECT fingerprint, status, body FROM command_receipts WHERE user_id = ? AND idempotency_key = ?",
                    (user_id, key),
                ).fetchone()
                return (row[0], row[1], row[2]) if row else None

    def settle_command_receipt(self, user_id: str, key: str, status: int, body: str) -> None:
        with self._get_connection() as conn:
            conn.execute(
                "UPDATE command_receipts SET status = ?, body = ? WHERE user_id = ? AND idempotency_key = ?",
                (status, body, user_id, key),
            )

    def release_command_receipt(self, user_id: str, key: str) -> None:
        """Forget an attempt that left nothing to replay, so the same key may run again."""
        with self._get_connection() as conn:
            conn.execute(
                "DELETE FROM command_receipts WHERE user_id = ? AND idempotency_key = ? AND status IS NULL",
                (user_id, key),
            )
