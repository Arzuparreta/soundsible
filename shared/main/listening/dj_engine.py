"""Stable DJ entry points; implementation lives in :mod:`shared.main.dj`.

Acquisition owns the only cache and worker pool. Musical modules are pure and
can be imported without loading SQLite, FFmpeg or the HTTP application.
Private test injection points live in their owning modules (see docs/internal/dj/ARCHITECTURE.md).
"""

from shared.main.dj.contracts import ANALYSER_VERSION
from shared.main.dj.routes import order_continuous_route, order_route, route_to_request
from shared.main.dj.store import analyse_audio, analysis_identity, cached_analysis, request_analysis
from shared.main.dj.transitions import plan_transition
