"""One bounded public YouTube mix per seed, shared across every consumer."""

from __future__ import annotations

from concurrent.futures import Future
import time
import uuid
from typing import Any, Callable

from shared import work
from shared.database import instance_db

MIX_LIMIT = 50
executor = work.Executor("related", 4)


def submit(video_id: str, get_downloader: Callable[..., Any]) -> Future:
    demand = work.current()
    temporary = demand is None
    if temporary:
        demand = work.owner("related-" + uuid.uuid4().hex, 0)
        demand.expires = time.monotonic() + 30

    def fetch():
        db = instance_db()
        cached = db.get_related_mix(video_id, limit=MIX_LIMIT)
        if cached is not None:
            return cached
        work.check()
        downloader = get_downloader(open_browser=False).downloader
        rows = downloader.get_related_videos(video_id, max_results=MIX_LIMIT, enrich=False)
        work.check()
        db.set_related_mix(video_id, rows, coverage=MIX_LIMIT)
        return rows

    future = executor.submit(video_id, fetch, demand=demand)
    if temporary:
        future.add_done_callback(lambda _: demand.close())
    return future
