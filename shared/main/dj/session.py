"""DJ analysis demand on top of the base work scope (`shared/work_scope.py`), never a second cache."""

from __future__ import annotations

from contextlib import contextmanager

from flask import request

from shared import work
from shared.main.dj.timing import rate_mode
from shared.runtime import get_cache_dir


@contextmanager
def request_rates():
    """The analysis rates a DJ request asks for, for the length of that request."""
    with rate_mode(request.headers.get("X-Soundsible-Dj-Rates")):
        yield


def sync(tracks, revision) -> bool:
    """Make `tracks` this session's runway. False when the revision is stale.

    The caller prepares the cohort (analysis and prefetch) when this accepts it.
    """
    from shared.main.dj.store import analysis_identity

    demand = work.current()
    if demand is None:
        return False
    previous = getattr(demand, "route_revision", -1)
    if type(revision) is not int or revision < previous:
        return False
    demand.route_revision = revision
    demand.tracks = {analysis_identity(item): dict(item) for item in tracks}
    demand.retain("dj-analysis", set(demand.tracks))
    videos = {str(item.get("youtube_id") or item.get("id") or "") for item in tracks if not item.get("track_id")}
    demand.retain("preview-download", videos)
    demand.retain("preview-resolve", videos)
    return True


def preview_ready(video_id, path):
    """Only DJ sessions still needing these bytes may request analysis."""
    from shared.main.dj.store import request_analysis

    # The bounded owner registry is the demand index; no library/audio copies.
    with work._lock:
        owners = list(work._owners.values())
    for demand in owners:
        if not demand.active() or demand.key[0] != str(get_cache_dir()):
            continue
        for identity, item in list(getattr(demand, "tracks", {}).items()):
            if not item.get("track_id") and str(item.get("youtube_id") or item.get("id")) == video_id:
                try:
                    with work.using(demand):
                        request_analysis(path, identity, duration_hint=float(item.get("duration") or 0))
                except work.WorkCancelled:
                    continue
