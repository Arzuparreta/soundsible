"""One bounded public YouTube mix per seed, shared across every consumer."""

from __future__ import annotations

from collections.abc import Iterable
from concurrent.futures import Future
import time
import uuid
from typing import Any, Callable

from shared import work
from shared.database import instance_db

MIX_LIMIT = 50
executor = work.Executor("related", 4)


def cached(video_id: str, *, min_coverage: int) -> list[dict] | None:
    """Return the whole fresh cohort if it covers the requested depth."""
    return instance_db().get_related_mix(video_id, limit=min_coverage)


def cached_many(video_ids: Iterable[str], *, min_coverage: int) -> dict[str, list[dict]]:
    """Read covering cohorts in a batch. Missing seeds are left out."""
    return instance_db().get_related_mixes(video_ids, limit=min_coverage)


def get(video_id: str, get_downloader: Callable[..., Any], *, min_coverage: int) -> list[dict]:
    """Read a covering cohort or wait for the shared full extraction."""
    rows = cached(video_id, min_coverage=min_coverage)
    return rows if rows is not None else submit(video_id, get_downloader).result()


def submit(video_id: str, get_downloader: Callable[..., Any]) -> Future[list[dict]]:
    """Request the full cohort without waiting, under the current work owner."""
    demand = work.current()
    temporary = demand is None
    if temporary:
        demand = work.owner("related-" + uuid.uuid4().hex, 0)
        demand.expires = time.monotonic() + 30

    def fetch():
        available = cached(video_id, min_coverage=MIX_LIMIT)
        if available is not None:
            return available
        work.check()
        downloader = get_downloader(open_browser=False).downloader
        rows = downloader.get_related_videos(video_id, max_results=MIX_LIMIT, enrich=False)
        work.check()
        instance_db().set_related_mix(video_id, rows, coverage=MIX_LIMIT)
        return rows

    future = executor.submit(video_id, fetch, demand=demand)
    if temporary:
        future.add_done_callback(lambda _: demand.close())
    return future
