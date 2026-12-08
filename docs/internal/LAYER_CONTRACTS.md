# Layer 1 and Layer 2 contracts (draft)

**Status:** Draft — definition artifact for platform and implementation alignment.  
**Related:** [PREMIUM_QUALITY_CONTRACT.md](PREMIUM_QUALITY_CONTRACT.md) (outcome gates), [TELEMETRY_PRIVACY.md](../TELEMETRY_PRIVACY.md) (privacy and sinks).

This document freezes **boundaries** between layers, the **event catalog** for quality telemetry, and a **scorecard mapping** so Phase 1–3 work stays traceable to gates. It does not replace product sign-off on numerical targets (that lives in the Premium Quality Contract).

---

## 1. Scope of each layer

### Layer 1 — Premium Baseline (Phase 1) + structural prep for Phase 2

**Owns**

- Guided setup and library path resolution (music directory, persisted config, env overrides).
- **Migration truth path:** parse external exports → match against local library → confidence bands → user-visible confirmation → apply (e.g. playlist creation).
- **Playback and queue** correctness as exposed by the Station API and control plane (single source of truth for “what is playing”).
- **Local-only** JSONL telemetry for setup, migration, and play timing (see §3).

**Must not** (without an explicit Phase 3 contract revision)

- Require network upload of telemetry or listening data.
- Introduce obligatory third-party recommendation or “phone home” analytics.

### Layer 2 — Premium Intelligence (Phase 3)

**Owns**

- **Listening graph** inputs (repeatable, explainable features derived from on-device history and library signals).
- **Recommendation surfaces** with **human-readable reasons** on every response (contract tests gate).
- **Trust controls** (tune / hide / boost / etc. as designed per feature) and UX telemetry for adoption metrics.
- **Offline evaluation** dataset + CI-scored job before online cohort experiments.

**Consumes** Layer 1 outputs as **read-only inputs** where possible (library IDs, play outcomes, migration-derived playlists). Writers for `listening-events.jsonl` and Layer 2 reco events are **out of scope for Phase 1** unless a dedicated task enables them with schema version bump.

---

## 2. Data and API boundaries

| Concern | Layer 1 | Layer 2 |
|--------|---------|---------|
| Library metadata & playlists | Source of truth in existing metadata store | Reads; may annotate with reco tags in extension fields or sidecar docs per future ADR |
| Playback / queue state | Station API + engine; queue consistency tests | Reads outcomes; may suggest queue inserts only through defined APIs |
| Migration batches | `batch_id` in telemetry + API responses | May use imported playlists as cold-start signal later |
| Explainability strings | N/A | Required on every reco API response once Layer 2 ships |
| Telemetry files | `setup-events`, `migration-events`, `play-timing` | Future: `listening-events`, reco outcome logs (local-first, same privacy contract unless otherwise agreed) |

**Versioning:** Each JSONL record includes `"v": <int>`. Additive fields may appear within the same `v`; breaking changes require a new `v` and a short migration note in this file and [TELEMETRY_PRIVACY.md](../TELEMETRY_PRIVACY.md).

---

## 3. Event catalog (`v: 1`)

All events are append-only JSON lines. Common fields: `v`, `event`, `ts` (Unix seconds unless noted).

### 3.1 `setup-events.jsonl` (Layer 1)

| `event` | When emitted | Payload (required / optional) | Status |
|---------|----------------|------------------------------|--------|
| `setup_music_dir_saved` | `POST /api/setup/music-dir` succeeds | `env_override` (bool) | **Implemented** |
| `setup_session_started` | First contact of a guided setup session (future: wizard open) | `setup_session_id` (uuid), optional `client` | **Implemented** (`POST /api/setup/session`; emits once per new id) |
| `setup_step_completed` | Operator completes a named setup step | `setup_session_id`, `step` (string) | **Implemented** (`music_dir` on `POST /api/setup/music-dir` when `setup_session_id` present) |
| `setup_first_play` | First confirmed playback after session start (gate: time-to-first-play) | `setup_session_id`, optional `track_id`, `elapsed_ms_since_session` | **Implemented** (`POST /api/setup/first-play`; the retired local-player endpoint cannot confirm playback) |
| `setup_error` | Recoverable setup failure | `setup_session_id`, `code`, `message` (no secrets) | **Implemented** (invalid music dir path with `setup_session_id`) |

**Gate note:** The Phase 1 setup gate in [PREMIUM_QUALITY_CONTRACT.md](PREMIUM_QUALITY_CONTRACT.md) needs a correlated `setup_session_id` and `setup_first_play`; the web player registers a session (`POST /api/setup/session`) and posts `setup_first_play` (or play-with-session) for eligible library tracks. Rollups: `scripts/setup_gate_rollup.py`.

### 3.2 `migration-events.jsonl` (Layer 1)

| `event` | When emitted | Payload | Status |
|---------|----------------|---------|--------|
| `migration_import_preview_started` | `POST /api/migration/preview` after parse | `batch_id`, `format`, `source_rows` | **Implemented** |
| `migration_import_preview_completed` | After matching | `batch_id`, `format`, `total`, `matched`, `auto_accept`, `needs_confirmation`, `unmatched`, `matched_ratio` | **Implemented** |
| `migration_import_apply` | Playlist import committed | `playlist_name`, `track_count` | **Implemented** |
| `migration_row_decision` | User confirms/rejects a row (future repair UX) | `batch_id`, `source_index`, `decision`, optional `track_id` | **Implemented** (`POST /api/migration/row-decision`) |

**Confidence policy (implementation):** Matching gives one of two levels (`shared/main/migration/match.py`): **1.0**, silent auto (one ISRC, or title and artist agree with nothing conflicting), and **0.90**, confirm (album or running time conflicts, or only one of title and artist agrees). Auto stays at **≥0.95**. The Premium Quality Contract states auto-accept at **≥0.90** with explicit confirmation below that; the code is **stricter** on silent auto. Align copy and contract in a future sign-off pass if product wants 0.90 silent auto.

### 3.3 `play-timing.jsonl` (Layer 1 instrumentation; Phase 2 gate)

| `event` | When emitted | Payload | Status |
|---------|----------------|---------|--------|
| `play_timing` v1 | Legacy `POST /api/playback/play-timing` | `segments`; optional `track_id`, `device_id`, `phase` | **Compatible; excluded from v2 SLO** |
| `play_timing` v2 | Browser attempt or correlated Station stream | `attempt_id`, `source_kind`, `cache_state`, `trigger`, `queue_lane`, `terminal_state`, `egress`, bounded `segments`; optional failure reason | **Implemented** |

Version 2 makes cancellation and recovery explicit. `server_stream_ready` and
`ui_click_to_playing` rows join on `attempt_id`; the local report uses the
server's cache/egress classification and never infers it in the browser.

The account-local `playback-traces.sqlite3` browser recorder also carries
additive DJ observations: `dj.session_started/ended`, `dj.route`, `dj.selected`,
`dj.refined`, `dj.committed`, `dj.outcome`, `dj.interaction` and
`dj.direction_changed`. Opaque `djSession`, `edgeId` and `transitionId` fields
join planning, accepted analysis and actual execution without upload times.
Mixer events retain their armed attempt's identity. Unknown readings stay null.
This evidence never feeds recommendation learning; see
[the field contract](dj/SESSION_CAPTURE.md).

### 3.4 `listening-events.jsonl` and `library.db` recommendation profile (Layer 2 — active)

Version 2 writers are per account and local only. Positive inputs are actual
30-second playback plus explicit saves, playlist additions, and subscriptions.
`not_interested` is an undoable, exact-item soft negative: repeated feedback
reduces probability monotonically but never blacklists or removes a candidate.
Skips are neutral. Search queries and search clicks are not stored, and search
ranking never reads the profile. SQLite updates the aggregate profile and audit
event atomically; JSONL remains the inspectable local event log.

---

## 4. Premium quality scorecard (roll-up)

One-page mapping from **user outcomes** to **signals** (product scorecard requested in plan “Next Steps” #1).

| Outcome | Contract § | Primary signals | Telemetry / tests | Layer |
|--------|------------|-----------------|---------------------|-------|
| Setup → first play | §1 | Success %, median time, “shell intervention” tagging | `setup-events` + `play-timing`; read-only rollup `scripts/setup_gate_rollup.py` | L1 |
| Migration trust | §2 | Match rate on fixtures; confirmation rate | `migration-events` + audit reports | L1 |
| Playback responsive & stable | §3 | route-specific v2 `click_to_playing_ms` p95; stall/recovery rate; queue tests | `play-timing` + `scripts/playback_report.py` + automated queue checks | L1 → L2 |
| Discovery usefulness | §4 | 30s play rate; offline eval score; uplift | Layer 2 reco + eval job | L2 |
| Trust, explainability, control | §5 | 100% reason field; control adoption; privacy checklist | API tests + Layer 2 UX events | L2 |

---

## 5. Phase 1 implementation backlog (engineering)

Ordered for **token-efficient** progress toward signed Phase 1 gates:

1. **Setup funnel model:** backend support for `setup_session_id`, `setup_session_started`,
   `setup_step_*`, and `setup_first_play` is done (see §3.1). SolidJS client wiring
   remains part of the `new-ui` parity work.
2. **Gate script:** ~~read-only tool `scripts/setup_gate_rollup.py` — estimates setup success and time-to-first-play from JSONL for a date window; no network.~~ **Done** (`--since` / `--until`, median time-to-first-play; see `tests/test_setup_funnel.py`).
3. **Migration repair UX events:** ~~emit `migration_row_decision` when UI confirms/changes rows; extend import apply payload with `batch_id` when available.~~ **Row decision + batch_id on apply shipped** (repair UI still optional).
4. **Reference import fixtures:** ~~versioned test fixtures + documented expected match rates for the migration gate.~~ **Done** — see `tests/fixtures/migration/` (`manifest.json`, `README.md`) and `tests/test_migration_reference_fixtures.py`.

---

## 6. Change control

- Edits to event **names**, **required fields**, or **layer ownership** require updating this doc and a one-line note in [TELEMETRY_PRIVACY.md](../TELEMETRY_PRIVACY.md) or contract docs as appropriate.
- Relaxing privacy “Never collected” rules requires explicit product + privacy review and is not implied by Layer 2 work.
