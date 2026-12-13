"""Short-lived station selections for the candidates returned by catalog acquisition."""

import json
import re
from time import time

from shared.identity import signing
from shared.identity.user_context import current_user_id
from shared.refs import Ref

_PURPOSE = "catalog-download-selection"
_REVIEW_SECONDS = 10 * 60
_VIDEO_ID = r"[A-Za-z0-9_-]{11}"


def _payload(ref: Ref, video_id: str, expires: int) -> str:
    return json.dumps([current_user_id(), str(ref), video_id, expires], separators=(",", ":"))


def review_candidates(ref: Ref, candidates: list[dict]) -> list[dict]:
    expires = int(time()) + _REVIEW_SECONDS
    seen = set()
    review = []
    for candidate in candidates:
        video_id = candidate.get("video_id") or candidate.get("id")
        if not isinstance(video_id, str) or not re.fullmatch(_VIDEO_ID, video_id) or video_id in seen:
            continue
        seen.add(video_id)
        signature = signing.sign(_PURPOSE, _payload(ref, video_id, expires))
        review.append({
            "video_id": video_id,
            "title": candidate.get("title") or video_id,
            "channel": candidate.get("channel") or "",
            "selection": f"{video_id}.{expires}.{signature}",
        })
    return review


def selected_video(ref: Ref, selection: object) -> str | None:
    if not isinstance(selection, str):
        return None
    match = re.fullmatch(rf"({_VIDEO_ID})\.([0-9]{{1,12}})\.([a-f0-9]{{32}})", selection)
    if match is None:
        return None
    video_id, expiry, signature = match.groups()
    expires = int(expiry)
    if expires <= time() or not signing.verify(_PURPOSE, _payload(ref, video_id, expires), signature):
        return None
    return video_id
