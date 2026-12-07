"""Bind a request to the work owner its client declared (`X-Soundsible-Work`).

Work started inside the request belongs to that owner, so the client can cancel
it, and a newer request for the same route retires the older one. Products add
their own per-request context through `shared.product_hooks`.
"""

from __future__ import annotations

import hashlib
import json
import uuid
from contextlib import ExitStack
from functools import wraps

from flask import jsonify, request

from shared import product_hooks, work


def scoped(fn):
    @wraps(fn)
    def wrapped(*args, **kwargs):
        raw = request.headers.get("X-Soundsible-Work")
        request_scope = None
        parent = None
        try:
            if raw:
                value = json.loads(raw)
                demand = work.owner(value["client"], value["epoch"])
                if request.path.startswith("/api/preview/") and "interests" in value:
                    from shared.url_utils import validate_youtube_video_id

                    ids, revision = value["interests"], value.get("revision")
                    if not isinstance(ids, list) or len(ids) > 64 or type(revision) is not int:
                        raise ValueError("invalid preview interest")
                    if revision >= getattr(demand, "interest_revision", -1):
                        demand.interest_revision = revision
                        demand.preview_keys = {str(vid) for vid in ids if validate_youtube_video_id(str(vid))}
                        demand.retain("preview-download", demand.preview_keys)
                        demand.retain("preview-resolve", demand.preview_keys)
            else:
                # Old clients cannot release explicitly. Their actual DJ calls
                # are a renewable, bounded demand, rather than an endless job.
                data = request.get_json(silent=True) or {}
                session = str(data.get("session_id") or uuid.uuid4().hex)
                demand = work.owner("legacy-" + hashlib.sha256(session.encode()).hexdigest(), 0)
            request_id = request.headers.get("X-Soundsible-Work-Request")
            if request_id:
                if not work._KEY.fullmatch(request_id) or request_id in demand.cancelled_requests:
                    raise work.WorkCancelled()
                child = demand.children.get(request_id)
                if child is None:
                    child = work.Owner((*demand.key, request_id), demand.epoch)
                    child.parent, child.path = demand, request.path
                    child.fingerprint = hashlib.sha256(
                        json.dumps(request.get_json(silent=True), sort_keys=True).encode()
                    ).hexdigest()
                    # An identical retry still needs the pending neighbourhood.
                    # Transfer its interests before retiring the old request;
                    # a changed route cancels the old work immediately.
                    for old_id, old in list(demand.children.items()):
                        if getattr(old, "path", None) == request.path and (
                            old.closed or getattr(old, "waiting_retry", False)
                        ):
                            if getattr(old, "fingerprint", None) == child.fingerprint:
                                with work._lock:
                                    for job in list(old.jobs):
                                        job.add(child)
                            old.close()
                            demand.finish_request(old_id)
                            demand.children.pop(old_id, None)
                    demand.children[request_id] = child
                parent, request_scope = demand, child
                demand = child
            with work.using(demand), work.interruptible(demand), ExitStack() as contexts:
                product_hooks.enter_request_contexts(contexts)
                warming = False
                try:
                    result = fn(*args, **kwargs)
                    if not request.path.endswith("dj-work"):
                        work.check()
                    response = result[0] if isinstance(result, tuple) else result
                    payload = response.get_json(silent=True) if hasattr(response, "get_json") else response
                    warming = isinstance(payload, dict) and payload.get("warming") is True and not payload.get("items")
                    return result
                finally:
                    if request_scope is not None:
                        request_scope.waiting_retry = warming
                        if warming:
                            # These seeds answer the explicitly advertised retry.
                            # Unused source resolutions have no future consumer.
                            request_scope.retain("planner-resolution", set())
                        else:
                            request_scope.close()
                        parent.finish_request(request_id)
        except work.WorkCancelled:
            return jsonify({"error": "obsolete work", "code": "obsolete_work"}), 409
        except (ValueError, KeyError, TypeError):
            return jsonify({"error": "invalid work owner"}), 400

    return wrapped
