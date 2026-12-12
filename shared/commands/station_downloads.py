"""Account-scoped view and commands for the station's durable acquisition queue."""

from __future__ import annotations

import math

from shared import commands
from shared.identity.user_context import current_user_id
from shared.refs import Ref, opaque, unpack

_CANCEL = "cancel_download_job"
_RETRY = "retry_download_job"
_RETRYABLE = {"failed", "interrupted"}
_STATUS_ORDER = {"downloading": 0, "pending": 1, "failed": 2, "interrupted": 2}


def _account() -> str:
    user_id = current_user_id()
    if not user_id:
        raise commands.CommandError("A download queue belongs to an account.", 403, "account_required")
    return user_id


def _text(item: dict, *keys: str) -> str:
    return next((value.strip() for key in keys if isinstance(value := item.get(key), str) and value.strip()), "")


def queue_snapshot(*, can_manage: bool) -> dict:
    from shared.acquisition.download_pump import queue_manager_dl

    rows = queue_manager_dl.list_items(_account())
    rows = [row for row in rows if row["status"] in _STATUS_ORDER]
    rows.sort(key=lambda row: _STATUS_ORDER[row["status"]])
    jobs = []
    for row in rows:
        status = row["status"]
        actions = []
        if can_manage:
            if status in _RETRYABLE:
                actions.append(_RETRY)
            actions.append(_CANCEL)
        job = {
            "ref": str(Ref("download_job", opaque(row["id"]))),
            "title": _text(row, "display_title", "podcast_title", "song_str") or "Download",
            "status": status,
            "actions": actions,
        }
        subtitle = _text(row, "display_artist", "podcast_show_title")
        if subtitle:
            job["subtitle"] = subtitle
        if status in _RETRYABLE:
            job["detail"] = _text(row, "error_message") or "The station could not finish this download."
        elif status == "downloading":
            detail = " · ".join(filter(None, (_text(row, "speed"), _text(row, "eta"))))
            if detail:
                job["detail"] = detail
            if row.get("phase") in ("preparing", "processing"):
                job["phase"] = row["phase"]
        percent = row.get("progress_percent")
        if job.get("phase") == "processing":
            job["progress_percent"] = 100
        elif isinstance(percent, (float, int)) and math.isfinite(percent):
            job["progress_percent"] = max(0, min(100, percent))
        jobs.append(job)
    return {"jobs": jobs}


def _job_id(ref: Ref) -> str:
    try:
        job_id, = unpack(ref.id)
        if isinstance(job_id, str) and job_id:
            return job_id
    except ValueError:
        pass
    raise commands.CommandError("Invalid download job reference.", 422, "invalid_ref")


def _cancel(ref: Ref, _args: commands.Args) -> dict:
    from shared.acquisition.download_pump import queue_manager_dl

    if queue_manager_dl.remove_item(_job_id(ref), user_id=_account()) is None:
        raise commands.CommandError("This download job is no longer in the queue.", 404, "unknown_ref")
    return commands.result("done")


def _retry(ref: Ref, _args: commands.Args) -> dict:
    from shared.acquisition.download_pump import retry_download_job

    if retry_download_job(_job_id(ref), user_id=_account()) is None:
        raise commands.CommandError("This download job can no longer be retried.", 404, "unknown_ref")
    return commands.result("queued")


commands.register(_CANCEL, "download_job", _cancel)
commands.register(_RETRY, "download_job", _retry)
