"""One shape for API errors, and one place unhandled ones are turned into it.

Error responses used to be hand-built per route, so the same failure answered
`{"error": ...}` in one place, `{"status": "failed", "reason": ...}` in another,
and `{"error": ..., "results": []}` in a third — and anything the route did not
anticipate escaped as Flask's HTML 500 page, which a JSON client cannot read.
Several handlers also reported crashes with `traceback.print_exc()`, which
bypasses logging entirely and never reaches the log file the desktop app ships.

`api_error` builds the body; `register_error_handlers` catches what is left.
Existing bodies are not rewritten wholesale — the client reads specific keys in
places — so this is the floor, not a migration.
"""

from __future__ import annotations

import errno
import logging
import sqlite3
from typing import Any, Optional

from flask import Flask, jsonify, request
from werkzeug.exceptions import HTTPException

logger = logging.getLogger(__name__)


def api_error(message: str, status: int = 400, *, code: Optional[str] = None, **extra: Any):
    """A JSON error response: `({"error": message, "code": code, ...}, status)`.

    `code` is the machine-readable half — the client switches on it, while
    `message` is only ever shown to a person.
    """
    body: dict[str, Any] = {"error": message}
    if code:
        body["code"] = code
    body.update(extra)
    return jsonify(body), status


def _retryable_error(message: str, *, code: str, retry_after: int = 2):
    response, status = api_error(message, 503, code=code)
    response.headers["Retry-After"] = str(retry_after)
    return response, status


def register_error_handlers(app: Flask) -> None:
    """Make every unhandled failure a JSON response, and log it once."""

    from shared.collection.library_lifecycle import LibraryPersistenceError

    @app.errorhandler(LibraryPersistenceError)
    def _persistence_error(exc):
        return api_error(str(exc), exc.status, code=exc.code)

    @app.errorhandler(TimeoutError)
    def _timeout_error(exc: TimeoutError):
        logger.warning("API: timeout on %s %s: %s", request.method, request.path, exc)
        is_pool = "connection pool exhausted" in str(exc).lower()
        return _retryable_error(
            "Server is temporarily busy; retry shortly.",
            code="db_pool_exhausted" if is_pool else "service_timeout",
            retry_after=2,
        )

    @app.errorhandler(sqlite3.OperationalError)
    def _sqlite_operational_error(exc: sqlite3.OperationalError):
        lowered = str(exc).lower()
        if "locked" in lowered or "busy" in lowered:
            logger.warning("API: database busy on %s %s: %s", request.method, request.path, exc)
            return _retryable_error("Database is temporarily busy; retry shortly.", code="database_busy", retry_after=2)
        logger.exception("API: sqlite error on %s %s", request.method, request.path)
        return api_error("Internal server error", 500, code="internal_error")

    @app.errorhandler(OSError)
    def _os_error(exc: OSError):
        if exc.errno == errno.ENOSPC:
            logger.error("API: disk full on %s %s", request.method, request.path)
            return _retryable_error("Server storage is full.", code="disk_full", retry_after=30)
        if exc.errno in (errno.EMFILE, errno.ENFILE):
            logger.error("API: file descriptor limit reached on %s %s", request.method, request.path)
            return _retryable_error("Server is temporarily busy; retry shortly.", code="resource_exhausted", retry_after=5)
        logger.exception("API: OS error on %s %s", request.method, request.path)
        return api_error("Internal server error", 500, code="internal_error")

    @app.errorhandler(HTTPException)
    def _http_exception(exc: HTTPException):
        # 404s and 405s are routine; anything else is worth a line.
        if exc.code and exc.code >= 500:
            logger.warning("API: %s on %s: %s", exc.code, request.path, exc.description)
        return api_error(exc.description or exc.name, exc.code or 500, code=exc.name.lower().replace(" ", "_"))

    @app.errorhandler(Exception)
    def _unhandled(exc: Exception):
        # `logger.exception` rather than `traceback.print_exc()`: the desktop
        # build writes logs to a file, and print goes nowhere the user can find.
        logger.exception("API: unhandled error on %s %s", request.method, request.path)
        return api_error("Internal server error", 500, code="internal_error")
