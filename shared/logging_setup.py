"""Shared console logging for native and container engines."""

import logging
import os


class _RedactingFormatter(logging.Formatter):
    """Formats as the handler's own formatter did, then removes media keys.

    It works on the finished line, so a key in the message, its arguments, an
    exception or a traceback is caught alike (`shared.identity.media_keys`).
    """

    def __init__(self, inner: logging.Formatter):
        super().__init__()
        self.inner = inner

    def format(self, record: logging.LogRecord) -> str:
        from shared.identity.media_keys import redact

        return redact(self.inner.format(record))


def configure_logging() -> None:
    logging.basicConfig(
        level=os.getenv("SOUNDSIBLE_LOG_LEVEL", "INFO").upper(),
        format="%(asctime)s %(levelname)s %(name)s: %(message)s",
    )
    redact_handlers(logging.getLogger())


def redact_handlers(logger: logging.Logger) -> None:
    """Make every handler on ``logger`` drop media keys from what it writes."""
    for handler in logger.handlers:
        if not isinstance(handler.formatter, _RedactingFormatter):
            handler.setFormatter(_RedactingFormatter(handler.formatter or logging.Formatter()))
