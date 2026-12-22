# Internal documentation

Documents for people and agents working on Soundsible itself: architecture,
contracts, handoffs, audits, measurements and design notes. User guides live
one level up, in [`docs/`](../README.md), and only those are published on the
Soundsible website.

A document belongs here when its reader is changing Soundsible, not using it.
Handoffs and status tables are kept current; dated audits, slices and
measurement reports record what was true when they were written.

## Architecture and contracts

| Document | Covers |
| --- | --- |
| [Architecture](ARCHITECTURE.md) | Processes, components and data flow. |
| [Playback queue contract](PLAYBACK_QUEUE_CONTRACT.md) | Occurrence-based play order in the web player. |
| [Artwork](ARTWORK.md) | Artwork storage, variants and delivery. |
| [Lyrics recovery](LYRICS_RECOVERY.md) | Lyrics lookup polling and retries. |
| [Mobile lists](MOBILE_LISTS.md) | The shared `MusicListRow` composition below 1024 CSS pixels. |
| [Layer contracts](LAYER_CONTRACTS.md) · [Premium quality contract](PREMIUM_QUALITY_CONTRACT.md) | Draft quality gates and telemetry boundaries. |
| [Releasing](RELEASING.md) | Versioning and the release process. |

## Handoffs

Read the matching handoff before continuing one of these lines of work.

| Area | Handoff |
| --- | --- |
| Android port | [android/HANDOFF.md](android/HANDOFF.md) — development setup in [ANDROID.md](ANDROID.md) |
| iOS app | [ios/REWORK_HANDOFF.md](ios/REWORK_HANDOFF.md) — the rework toward web-quality experience and architecture; [ios/DEVELOPMENT.md](ios/DEVELOPMENT.md) — installing, driving and observing the app on an iPhone from Linux |
| DJ mode | [dj/HANDOFF.md](dj/HANDOFF.md) — responsibilities in [dj/ARCHITECTURE.md](dj/ARCHITECTURE.md), direction in [dj/DIRECTION.md](dj/DIRECTION.md) |
| Discovery & recommendations | [discovery/HANDOFF.md](discovery/HANDOFF.md) — gap study vs. Spotify/Apple Music, backlog, and decisions |
| Architecture review | [audits/ARCHITECTURE_HANDOFF.md](audits/ARCHITECTURE_HANDOFF.md) |
| Resource optimization | [audits/ENGINEERING_HANDOFF.md](audits/ENGINEERING_HANDOFF.md) |
| Web UI architecture review | [audits/WEB_UI_REVIEW_HANDOFF.md](audits/WEB_UI_REVIEW_HANDOFF.md) |
| Remote control | [remote/HANDOFF.md](remote/HANDOFF.md) — wire contract in [remote/CONTRACT.md](remote/CONTRACT.md) |
| Soundsible Classic | [classical/HANDOFF.md](classical/HANDOFF.md) — classical music product: study, sources, decisions, architecture and implementation order |
| Platform architecture | [platform/HANDOFF.md](platform/HANDOFF.md) — engine API channels and contracts, and how web, Android, iOS and car clients share them |

## Folders

| Folder | Contents |
| --- | --- |
| [`android/`](android/) | Port plan, slices, release gates, evidence and capability files read by the release scripts. |
| [`dj/`](dj/) | DJ analysis work packages (P12–P18), detector comparison and probes. |
| [`classical/`](classical/) | Soundsible Classic study, specification and status handoff. |
| [`discovery/`](discovery/) | Discovery, recommendations and music sources study, backlog and iteration handoff. |
| [`platform/`](platform/) | Engine API shape, cross-platform contracts and client architecture handoff. |
| [`audits/`](audits/) | Dated engineering and architecture reviews. |
| [`performance/`](performance/) | Performance investigations with their raw results. |
| [`engineering/`](engineering/) | Library integrity, recovery and catalog reconciliation. |
| [`design/`](design/) | View redesign notes. |
| [`showcase/`](showcase/) | README device composition, demo GIF (and its downstream landing pages), and social card. |
| [`measurements/`](measurements/) | Raw measurement records. |

## Other notes

[Performance](PERFORMANCE.md) · [Fast resolution](performance/fast-resolution.md) ·
[Playback diagnosis](PLAYBACK_DIAGNOSIS.md) ·
[UI rebuild plan](UI_REBUILD_PLAN.md) · [Appliance rework plan](appliance-rework-plan.md)

Some of these are working notes that are no longer maintained; the
[roadmap](../ROADMAP.md) is the current product direction.
