# iOS rework handoff (2026-12-18)

The iOS app reached feature *coverage* with I44 (`feat/ios-complete-parity`,
PR #643), but not a finished product. Features fail against the engine (DJ
answers `invalid work owner`), the screens look like stock SwiftUI rather than
Soundsible, and the app target is two god objects with screens around them.
The owner asked for a rework on one branch until the app is **as good an
experience as the web UI**, using the web's design primitives as the
reference, with clean, modular and efficient code.

Work happens on `feat/ios-rework`, branched from `main` at `369174d1`
(Release 0.51.1). It is pushed as it progresses. No pull request is opened
until the whole rework is done.

Read with it:

- [Platform handoff](../platform/HANDOFF.md): channels, the I-items, and
  [shared client behaviour](../platform/HANDOFF.md#shared-client-behaviour).
- [Design system](../ui/DESIGN_SYSTEM.md): the web primitives and the
  [Web ↔ SwiftUI catalog](../ui/DESIGN_SYSTEM.md#platform-neutral-primitive-catalog-web--swiftui).
- [iOS development](DEVELOPMENT.md): building, installing and driving the app
  on an iPhone from Linux.
- [DJ handoff](../dj/HANDOFF.md) and the [remote contract](../remote/CONTRACT.md).

Update the status table, the decisions and the iteration log as items change.

## Definition of done

The rework is done when all of these hold:

1. Every capability the app advertises works against a current engine, with
   no error the web does not also show. A live contract smoke run (R0) passes.
2. Side by side with the web UI on a phone (dark and light), each surface in
   the [surface list](#surfaces-to-match) reads as the same product: canvas,
   type, icons, rows, cards, sections, heroes, skeletons, empty and error
   states, mini player and Now Playing. Native chrome (tab bar, navigation
   bar, sheets, context menus) stays iOS 26.
3. The app target follows the layering below, with no type over ~400 lines
   and no feature reaching into another feature's state.
4. Lists of thousands of songs scroll without hitches and no screen recomputes
   its derived collections on every body evaluation.
5. All GitHub checks pass on the final head, and the physical iPhone
   walkthrough is recorded here.

## Baseline

| Check | Result on `369174d1` |
| --- | --- |
| `swift test` for `SoundsibleKit` (Docker `swift:6.3`, repo mounted read-only, `--scratch-path` outside it) | passes |
| App build | Only on the `macos-26` runner (`ios-build.yml`); no local toolchain |
| iPhone | iPhone 14 connected 2026-12-18: `doctor` all ok, the nightly IPA of `369174d1` (run 50277628252) installs with `plumesign`, launches, and screenshots. Home shows the system light canvas, a gold tab tint and a **More** tab (F6, F11, F12). |
| Size | 39 k lines of Swift outside the string catalog: app target 18 k, `SoundsibleKit` 21 k |

## Findings

### Functional and contract

| # | Finding | Evidence |
| --- | --- | --- |
| F1 | **DJ fails with "invalid work owner".** The client sends `X-Soundsible-Work: 1`. The engine parses the header as JSON and reads `value["client"]` and `value["epoch"]`; an integer raises `TypeError`, answered as `400 {"error": "invalid work owner"}` on `dj-plan`, `dj-place`, `dj-repair` and `dj-transition`. Reproduced on the local engine on 2026-12-18: the same request with `{"client","epoch"}` passes the owner check. Reproduced on the iPhone the same day: picking a playlist as a source logs `POST /api/discovery/music/dj-plan -> 400`, shows the error, and leaves the booth on "Building the DJ route" forever: a failed plan never leaves the `starting` phase. | `SoundsibleClient+Dj.swift` (`djWorkHeaders`), `shared/work_scope.py` |
| F2 | DJ work is not owned the way the engine expects. `dj-work` sync is sent without the header, so it lands on a `legacy-…` owner different from the planning calls; there is no `X-Soundsible-Work-Request` id per plan/place/repair, so a superseded request is never cancelled; no `X-Soundsible-Dj-Rates` (the web sends `fixed` on Apple mobile). | web `lib/http.ts`, `lib/sessionWork.ts` |
| F3 | DJ ignores `warming`/`retry_after`. A plan that answers `warming: true` with no items is treated as an exhausted route. | `PlayerModel+Dj.swift`; web `stores/dj.ts` phases |
| F4 | DJ is a separate re-implementation: `SoundsibleCore/DJ/*` (1.4 k lines) plus `PlayerModel+Dj.swift` (577 lines) mirror the web's `stores/dj.ts` (1.7 k lines) by hand, with no shared vectors beyond the queue ones. Behaviour drift is unmeasured. | `ios/SoundsibleKit/Sources/SoundsibleCore/DJ/` |
| F28 | **Signed-in accounts lose the session.** A token from `POST /api/v1/session/login` (onboarding's sign-in mode) is not a paired-device token, so `GET /api/pairing/verify` answers `403 Paired device token required`. `AppModel.refreshSession()` verifies before it stores the handshake, so the error lands in `stationFailure` and capabilities stay empty. Reproduced on the local engine on 2026-12-18; the app-side consequence is read from the code and has to be confirmed on the phone. | `SoundsibleClient.verifyPairing()`, `shared/api/routes/pairing.py` (`require_pairing_scope`) |
| F5 | Nothing checks the app's requests against a live engine. Unit tests stub the transport, so a header or body the engine rejects (F1) passes CI. | `SoundsibleClientTests.swift` |

The remaining client paths all exist in `shared/contracts/routes.json`; F1 is a
payload/header defect, so the rest of the client has to be checked the same way
(R0, live smoke), not by route names.

### Information architecture

| # | Finding |
| --- | --- |
| F6 | Up to eight tabs (Home, Discover, Library, Podcasts, DJ, Downloads, Search, Settings) spill into a **More** tab. The web has five primary destinations, a collection group, and a user-chosen bottom bar of 3–5 entries (default Home, Favourites, Search, Settings). |
| F7 | **DJ is a tab and a form** (`DjWorkspaceView`: a `List` of toggles and buttons). On the web DJ is a *mode of the player* (Normal / DJ switch at the top of Now Playing, stage + route panel, errands that borrow the app to pick music). |
| F8 | **Discover is its own tab**; on the web discovery lives inside Search (`SearchDiscovery`). |
| F9 | **Library is one 529-line screen** switching eight stringly-typed segments (`"all-tracks"`, `"offline"`, …) through `@AppStorage`. The web gives Songs, Albums, Artists, Playlists, Favourites, Bookmarks and Downloads their own destinations with one shared collection view. |
| F10 | **Now Playing stacks sheets**: Queue, Lyrics, Connect and the DJ workspace each open a sheet over the Now Playing sheet (15 `.sheet(` in the app). The web keeps one player surface with in-surface panels (Lyrics, Queue) and a mode switch. |

### Visual system

| # | Finding | Evidence |
| --- | --- | --- |
| F11 | **The canvas is never painted.** `bgBase`/`bgRaised` from the generated tokens are not applied anywhere; screens sit on the system grouped background. | `grep bgBase ios/App` → nothing |
| F12 | **Wrong accent.** `AccentColor.colorset` is brand gold `#E0BC00`, so every system control and the 13 `Color.accentColor` uses are gold. The web accent is neutral silver (`accent` token) or the artwork accent. | `Assets.xcassets/AccentColor.colorset` |
| F13 | **Wrong typeface and scale.** The web sets Plus Jakarta Sans with the `text-*` scale per density; the app uses SF with ad-hoc Dynamic Type styles (`.caption` ×46, `.subheadline` ×23, `.title` ×13). The type tokens are generated into Swift and unused. | `tokens.json` `font`, `text`; `DesignTokens.Density` |
| F14 | **Tokens bypassed.** 71 `.foregroundStyle(.secondary)`, 6 `.red`, 18 `Form`s styled by the system. `DesignAppearance` (palette, density, artwork accent) is read in 14 places. | app views |
| F15 | **Icons.** 84 distinct SF Symbols chosen ad hoc (`wand.and.stars` for DJ, `quote.bubble` for lyrics, …). The web draws its own line icon set (`design/icons.tsx`, 2 px stroke, round caps). | |
| F16 | **Three row components**: `SoundsibleDesign.MediaRow`, app `ArtworkMediaRow`, app `SongRowView` composing both. Rows hard-code `HStack(spacing: 8)`, `.frame(width: 32)`, `radiusXs`, instead of `rowH`, `coverSm`, `controlH`. | `MediaArtwork.swift`, `SongRowView.swift` |
| F17 | **Skeletons** are generic bones (`PageSkeletonPlaceholder`) rather than the loaded row/rail/hero geometry the web requires. | `SharedComponents.swift` |
| F18 | **Player presentation** lacks the web's artwork backdrop (`StageBackdrop`), stage text, mini-player capsule with progress line, and footer panel buttons. Transport uses filled SF glyphs at system sizes. | `NowPlayingView.swift`, `RootView.MiniPlayerBar` |

### Architecture and code quality

| # | Finding |
| --- | --- |
| F19 | **`AppModel` (761 lines) is a god object**: pairing and auth, handshake, capabilities, collection cache, socket routing, podcast country, downloader preferences, paired devices, discovery settings, collection commands, deep links. Seven ad-hoc "owner" strings (`"\(pairingGeneration):\(account.id)"`) and hand-written in-flight guards are repeated per feature. |
| F20 | **`PlayerModel` is a god object split across seven extension files** (~2.5 k lines, 37 `@ObservationIgnored` fields) that share mutable state: decks, Program, Radio, Autoplay, DJ, remote control, podcasts, loudness, listening, sleep timer. Extensions are not modules. |
| F21 | **Screens own data loading and decisions.** `HomeScreen`, `LibraryScreen`, `SearchScreen` fetch, cache, derive and draw in one `View`. The web's W1 split (screen model + view) has no iOS counterpart. |
| F22 | **`CarItem` is the universal playable type** (192 references), named after the retired `/api/car` API, and carries Sync rows, Page cards, offline copies and DJ entries alike. |
| F23 | **Stringly-typed destinations** (`AppDestination.librarySection(id: "favourites")`, `"all-tracks"`) and `@AppStorage` keys scattered through views. |
| F24 | `SharedComponents.swift` (467 lines) is a grab bag: alerts, accent modifiers, skeletons, load failure, DJ actions, radio actions, password fields. |

### Efficiency

| # | Finding |
| --- | --- |
| F25 | `LibraryScreen` sorts and filters the whole collection inside `body` (`displayedItems` runs `librarySongs(sort:filter:locale:)`, and `playableItems` runs it again). Thousands of songs are re-sorted on every state change. |
| F26 | The mini player resolves the current track against the collection on every render (`resolvedCurrentDisplay(in:)`). |
| F27 | Row artwork tasks are keyed per view with a synchronous cache probe in `body`; there is no shared decode budget per screen. |

## Target

### Principle

Content looks like Soundsible; chrome behaves like iOS. The app draws content
(canvas, type, rows, cards, sections, heroes, player stage) with the web's
primitives and tokens, and keeps iOS 26's tab bar, navigation stack, sheets,
context menus, swipe actions and system controls, tinted with the tokens.
That is the rule the [catalog](../ui/DESIGN_SYSTEM.md#layering-rule-ios-26)
already states; the app never applied it.

### Layers

```text
SoundsibleContract   generated, unchanged
SoundsibleCore       Foundation only, tested on Linux
  Session/            pairing, handshake, capabilities, AccountScope (one owner token)
  Collection/         Sync store, typed collection queries (songs, albums, …), cached projections
  Program/            PlayQueue, Radio, Autoplay lanes (exists)
  DJ/                 DjSession: plan/place/repair/transition over a DjWorkClient that owns
                      the work header, request ids, cancellation and warming retries
  Remote/             (exists)
SoundsibleDesign     SwiftUI, the only place styling decisions live
  Theme/              Theme (palette + density + type + motion) in the environment, fonts, icons
  Primitives/         MediaRow, MediaCard, Rail, SectionView, EntityHero, ActionBar, Chip,
                      HoldingButton, ProgressRing, Notice, EmptyState, Skeleton*, SearchField,
                      SettingsRow family, ArtworkView (+ pipeline protocol)
  Player/             MiniPlayer capsule, PlayerStage, StageBackdrop, transport, scrubber
ios/App
  Services/           AVFoundation decks, audio session, Now Playing, remote commands,
                      offline store, socket, artwork loader (adapters behind protocols)
  Features/<Name>/    <Name>Model (@Observable screen model) + <Name>View, one folder per
                      destination: Home, Search, Library, Collection, Entity, Podcasts,
                      Player, Queue, Lyrics, DJ, Devices, Settings/…, Pairing
  App/                composition root, navigation (typed routes), tab configuration
```

Rules:

- A view reads its feature model and design primitives only. Models talk to
  core stores and services; they never import SwiftUI-only types.
- `AppModel` becomes a composition root that builds stores and services and
  hands them to features. `PlayerModel` becomes `PlaybackController`
  (Program + decks) with DJ, remote, podcast progress, loudness and listening
  as collaborators with their own state, not extensions.
- One `AccountScope` (pairing generation + account id) replaces the seven
  owner strings; a small `ScopedTask` helper replaces the per-feature
  in-flight guards.
- `CarItem` is renamed to `PlayableItem` (wire decoding stays at the cache
  boundary) and destinations become typed (`Route.collection(.favourites)`).

### Surfaces to match

| iOS surface | Web reference | Notes |
| --- | --- | --- |
| Tab bar | `bottomNavigation.ts`, `primaryNavigation.tsx` | 3–5 configurable tabs, web defaults; the rest reachable from Library and Settings. No **More** tab. |
| Home | `routes/Home.tsx` | Resume banner, shortcuts, Page sections. |
| Search + Discover | `routes/Search.tsx`, `SearchDiscovery*` | Discover is Search's idle state. |
| Library hub and collections | `routes/Library.tsx`, `shell/CollectionView.tsx`, Songs/Albums/Artists/Playlists/Favourites/Bookmarks/Downloads | One collection view, one destination each. |
| Entity pages | `routes/Album.tsx`, `Artist.tsx`, `PlaylistDetail.tsx`, `PodcastShow.tsx`, `shell/EntityHero.tsx` | |
| Podcasts | `routes/Podcasts.tsx` | |
| Mini player | `shell/PlayerCompactDock.tsx` | Capsule, artwork, progress line, play/next; tab-bar accessory. |
| Now Playing | `shell/PlayerSurface.tsx`, `PlayerStage.tsx`, `StageBackdrop.tsx`, `PlayerWorkspace.tsx` | One surface; Normal / DJ switch; Lyrics and Queue panels inside it. |
| DJ | `main/components/AutoMode.tsx`, `AutoReferences.tsx`, `DjErrandBanner.tsx` | Booth, references, route; errands borrow the app. |
| Settings | `shell/SettingsShell.tsx`, `SettingsRows.tsx`, `SettingsSections.tsx` | Native grouped list styled with tokens. |
| Pairing / login | `shell/Login.tsx`, `PairDevice.tsx` | |

## Plan

Each item ends in a commit on `feat/ios-rework`. Items that change visible
screens are checked against web screenshots before they are marked done.

| # | Item | Status |
| --- | --- | --- |
| R0 | Verification loop: Kit tests in Docker; live contract smoke (`SoundsibleKit` test target gated by `SOUNDSIBLE_SMOKE_URL`/token, run against a local engine); iOS Simulator snapshot job on `macos-26` that renders each feature view with fixture data in dark and light and uploads PNGs; iPhone walkthrough script | open |
| R1 | DJ contract: `DjWorkClient` with `{"client","epoch"}` owner, per-request ids and cancellation, rates header, `dj-work` under the same owner, warming retries; smoke-tested end to end | open |
| R2 | Contract sweep: every `SoundsibleClient` call exercised by the smoke run; fix what the engine rejects | open |
| R3 | Theme foundation: `Theme` environment, canvas, token accent (drop gold `AccentColor`), Plus Jakarta Sans with token sizes mapped to Dynamic Type, motion tokens, nav/tab bar appearance from tokens | open |
| R4 | Icon set generated from `ui_web/src/design/icons.tsx` into template vector assets (`scripts/ios_icons.*`, checked in CI like strings and tokens) | open |
| R5 | Primitive catalog: one `MediaRow`, `MediaCard`, `Rail`, `SectionView`, `EntityHero`, `ActionBar`, `Chip`, `HoldingButton`, `Notice`, `EmptyState`, skeletons in loaded geometry, `SearchField`, settings rows; debug gallery screen used by the snapshot job | open |
| R6 | App architecture: composition root, `AccountScope`, feature folders with screen models, `PlaybackController` split, typed routes, `PlayableItem` rename | open |
| R7 | Navigation: configurable tab bar with web defaults, Library hub, Discover into Search, DJ out of the tab bar | open |
| R8 | Player: mini-player capsule, single Now Playing surface with backdrop, stage, Normal/DJ switch, in-surface Lyrics and Queue panels, devices | open |
| R9 | DJ experience: booth, references, route list with promote/remove, errands, mix status, mirroring `AutoMode` | open |
| R10 | Screen pass: Home, Search, Library collections, entity pages, podcasts, settings, pairing — each compared with the web | open |
| R11 | Efficiency: cached collection projections keyed by Sync cursor and sort, isolated position ticks, artwork decode budget | open |
| R12 | Acceptance: iPhone walkthrough recorded, docs updated (`platform/HANDOFF.md` I-items, `DESIGN_SYSTEM.md` catalog), PR with screenshots | open |

R0–R2 come first because every later step is judged by them. R3–R5 precede
the screens because the screens are built from them.

## Operating model

The owner launches one lead agent per working session and keeps the iPhone
connected over USB while it runs. The owner reviews once, at the end; nobody
waits for approval between items. The lead decides, delegates and integrates;
workers implement. The aim is the best result for the fewest tokens: no agent
reads what another has already distilled.

### Roles

| Role | Does | Does not |
| --- | --- | --- |
| Lead | Reads this handoff, plans the wave, writes worker briefs, merges worker branches into `feat/ios-rework`, runs CI, compares snapshots with the web, drives the iPhone, updates this file. | Implement slices; read whole source files a worker already owns. |
| Worker | Implements one slice in its own worktree on `ios-rework/<slice>`, runs the slice's checks, commits, pushes its branch, reports. | Edit this handoff, touch files outside its ownership, start subagents. |

### Waves

Workers in one wave own disjoint paths, so they run in parallel without
conflicts. A wave starts when the previous one is merged and green.

| Wave | Workers (slice → owned paths) | Model |
| --- | --- | --- |
| 1 | **Snapshots** R0a → `.github/workflows/ios-snapshots.yml`, `ios/project.yml` (test target only), `ios/Snapshots/` · **Contract** R0b+R1+R2 → `SoundsibleKit/Sources/SoundsibleCore/` (client, DJ), `SoundsibleKit/Tests/`, minimal call-site changes in `App/Model/PlayerModel+Dj.swift` · **Design foundation** R3+R4+R5 → `SoundsibleKit/Sources/SoundsibleDesign/`, `SoundsibleKit/Tests/SoundsibleDesignTests/`, `scripts/ios_icons.*`, `App/Resources/` (fonts, icons, accent) | Sonnet for all three |
| 2 | **Architecture** R6 → all of `ios/App/` (moves into `Services/`, `Features/`, `App/`; splits `AppModel` and `PlayerModel`; typed routes; `PlayableItem`). One worker: it reshapes every file, so it cannot share the tree. Behaviour and visuals unchanged. | Opus (the only Opus worker in the plan) |
| 3 | **Shell** R7 → `App/App/`, `Features/Pairing/` · **Player** R8+R9 → `Features/Player/`, `Features/Queue/`, `Features/Lyrics/`, `Features/DJ/`, `SoundsibleDesign/Player/` · **Browse** R10a → `Features/Home/`, `Features/Search/`, `Features/Podcasts/` · **Collection** R10b → `Features/Library/`, `Features/Collection/`, `Features/Entity/` · **Settings** R10c → `Features/Settings/`, `Features/Devices/` | Sonnet for all five |
| 4 | Lead: R11 efficiency fixes found in waves 2–3, R12 iPhone walkthrough, docs, PR | — |

A worker that needs a primitive another worker owns writes it locally in its
own feature folder, reports it, and the lead moves it into
`SoundsibleDesign` when merging.

### Cost rules

These rules come from the first lead session (2026-12-18), which spent
tokens and produced nothing: it launched wave 1 with two Opus workers, the
owner objected to the cost, the lead stopped the workers before the owner
had answered, then resumed them, and the owner paused the rework and had
wave 1 reverted. Every
worker had already read its context from scratch, so each stop and resume
paid for it again.

- **Model.** Workers run Sonnet. Opus is used for one worker only:
  Architecture (R6). A slice moves to Opus only after it has failed twice on
  Sonnet, and the lead records why in the iteration log.
- **Effort.** Workers run at `medium` effort (pass `effort: "medium"` when
  spawning). No worker runs at `high` or above.
- **Launch.** Before a wave starts, the lead posts one line to the owner
  with the workers, their models and their effort, then launches without
  waiting. The owner sees the cost before it is spent, and nothing pauses.
- **Never stop a running worker over cost.** A running worker has already
  paid for its context; stopping it throws that away and resuming it pays
  again. Let it finish, and apply a cheaper model or effort to the next
  spawn. Stop a worker only when it is doing the wrong thing.
- **Owner questions come first.** When the owner questions a decision
  mid-run, answer it and wait for the owner's reply before changing what is
  running. Do not act on a guess about what the owner wants.
- **Fewer cold starts.** The brief carries the few facts a worker needs
  (header format, file paths, token names), so the worker does not open this
  handoff or `DESIGN_SYSTEM.md` to find them. Two small workers that each
  read the same large document cost more than one that reads it once.
- **Worktrees from the rework branch.** The `Agent` tool's
  `isolation: "worktree"` branches from `main`, not from `feat/ios-rework`
  (it happened in the first session). The lead creates each worktree
  itself, `git worktree add -b ios-rework/<slice> <path> origin/feat/ios-rework`,
  and gives the worker its path, instead of using that option.

### Briefs and reports

A brief is self-contained and short: the slice's goal, the findings it
closes (by F-number), owned paths, the web files to mirror, the checks to
run, and "do not read" pointers (this handoff's other sections, unrelated
features). It cites file paths, never pastes their contents.

A report is at most ~200 words: branch and head SHA, what changed by area,
checks run with results, anything left open, and any primitive it added
outside its ownership. The lead reads reports, `git diff --stat`, and only
the hunks it needs to judge.

### Checks

| Check | Who | When |
| --- | --- | --- |
| `SoundsibleKit` tests: `docker run --rm -v "$REPO:/work:ro" -v "$SCRATCH/swiftbuild:/build" -w /work/ios/SoundsibleKit swift:6.3 swift test --parallel --scratch-path /build` | Every worker touching `SoundsibleKit` | Before each commit |
| Live contract smoke against the engine on `127.0.0.1:5005`, with the dedicated device token in `~/.config/soundsible-dev/ios-smoke.json` (`base_url`, `token`; mode 600, outside the repo; device "ios-rework smoke", revocable from the account's devices). It is a sign-in token, not a paired-device one (see F28). | Contract worker, then the lead after each wave | R1/R2 and wave ends |
| App build: `gh workflow run ios-build.yml --ref <branch>` (the workflow only runs on PRs by itself; macOS minutes are free on this public repository) | Every worker touching `ios/App` or `SoundsibleDesign` | Before reporting |
| Simulator snapshots (R0a), dark and light, compared with the web at the same viewport | Lead | Each wave end |
| iPhone: `scripts/ios_device.sh install run:<id>`, screenshots at 1/3 size | Lead | Waves 3 and 4 |

Web reference images come from the dev server with fixtures
(`SOUNDSIBLE_DEV_ENGINE=http://127.0.0.1:9 npm run dev`, Playwright at the
iPhone viewport); both sides use the contract examples in
`shared/contracts/api/examples/` where they can.

### Device preparation

Installs go through `plumesign` with the free Apple ID saved in
`~/.config/PlumeImpactor/`; every `install` signs again, so an expired
SideStore certificate does not block the loop. `usbmuxd` starts when the
phone is plugged in (its unit is static). If `plumesign` asks to sign in
again, only the owner can answer the two-factor prompt: ask once, through the
secret card.

### Starting a session

The lead's first actions: `git fetch origin`, check out `feat/ios-rework`,
read this file's status table, decisions, operating model and
[cost rules](#cost-rules) (not the
findings in full), run `scripts/ios_device.sh doctor`, then start the next
open wave.

## Open decisions

| # | Question | Recommendation |
| --- | --- | --- |
| Q1 | Typeface: Plus Jakarta Sans (as the web) or SF Pro | Plus Jakarta Sans for content and in-app titles, scaled with Dynamic Type; system chrome keeps SF. |
| Q2 | Icons: the web's set or SF Symbols | The web's set for product glyphs; SF Symbols only where iOS shows its own affordance (share sheet, AirPlay route picker). |
| Q3 | Chrome: native iOS 26 or a reproduction of the web's | Native, tinted with tokens. |
| Q4 | Tab bar: user-configurable like the web, or fixed | Configurable, 3–5 tabs, web defaults. |
| Q5 | DJ: a player mode as on the web, or a tab | Player mode. |
| Q6 | iPad layout in scope now | Keep it working; polish after iPhone. |
| Q7 | DJ logic: keep the Swift port, or generate shared rules from one source | Fix and slim the Swift client now (engine decides; device executes); generated DJ rules are a later platform item. |
| Q8 | Simulator snapshot job on the macOS runner (uses macOS minutes on every push to the branch) | Yes, on `feat/ios-rework` and on PRs touching `ios/`. |

## Decisions

| Date | Decision |
| --- | --- |
| 2026-12-18 | Rework on `feat/ios-rework` from `main` at `369174d1`; pushed continuously; one PR at the end. |
| 2026-12-18 | Operating model: one lead agent delegates to parallel workers in worktrees by wave; the owner keeps the iPhone connected during sessions and reviews everything at the end. |
| 2026-12-18 | Until the owner's final review, Q1–Q8 proceed on their recommendations. |
| 2026-12-18 | Rework paused by the owner after the first lead session; the plan stays as written. Workers run Sonnet at medium effort, with Opus only for Architecture (R6); see [cost rules](#cost-rules). |

## Iteration log

| Date | Change |
| --- | --- |
| 2026-12-18 | Study of `369174d1`: findings F1–F27, target layering, surface list and plan R0–R12. Baseline Kit tests pass in Docker. |
| 2026-12-18 | Operating model, waves, briefs, checks and session start recorded. Dedicated smoke token minted; F1 reproduced on the local engine and on the iPhone; F28 found. Device loop verified end to end. |
| 2026-12-18 | First lead session: wave 1 launched with two Opus workers and one Sonnet worker, stopped, resumed, then reverted on the owner's request; nothing was merged and every R-item is still open. The `ios-rework/*` branches, worktrees and CI runs were removed. Cost rules recorded. |
