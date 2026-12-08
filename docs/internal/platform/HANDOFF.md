# Platform architecture handoff (2026-12-08)

How the engine, its API and every Soundsible client (web, Android, iOS, desktop,
TV, car, third parties) should fit together so that a feature is defined once
and reaches each platform with the least per-platform work. This is a
**proposal for discussion**: nothing in it is decided until the
[decisions](#decisions) table says so. Update the status table, the open
decisions and the iteration log as items change.

Read with it:

- [Architecture](../ARCHITECTURE.md): processes, components and data flow as they are.
- [Architecture review](../audits/ARCHITECTURE_HANDOFF.md): the earlier engine
  review (items 1–12, closed).
- [Web UI review](../audits/WEB_UI_REVIEW_HANDOFF.md) and
  [design system](../ui/DESIGN_SYSTEM.md): the web layers and primitives.
- [Remote control contract](../remote/CONTRACT.md) and
  [playback queue contract](../PLAYBACK_QUEUE_CONTRACT.md): the two behaviour
  contracts every player already shares.
- [Android handoff](../android/HANDOFF.md), [phone library](../android/STANDALONE.md),
  [iOS development](../ios/DEVELOPMENT.md), [Classic handoff](../classical/HANDOFF.md).

All measurements below were taken on `main` at `1dbe024d`.

## Status

| # | Item | Status |
| --- | --- | --- |
| P0 | Agree on the principle, the primitives and the channels ([proposal](#proposal)); answer Q1–Q11 | open — Q1 and Q2 decided 2026-12-09; Q8 analysed, recommendation (c) awaiting confirmation |
| E1 | Classify every engine route by channel, audience, consumers and fate | proposed |
| E2 | One schema toolchain: extend `scripts/api_contract.py` to several schema files and to Swift output | proposed |
| E3 | Session handshake: engine version, contract version, products, capabilities, scopes | proposed |
| E4 | Media channel: one stable byte endpoint per playable reference, resolved when opened | proposed |
| E5 | Pages channel: `Page` / `Section` / `Card` / `Action` schema and `shared/pages/` | proposed |
| E6 | References: one encoding for every kind; playlists get a stable id | proposed |
| E7 | Sync channel: one collection document with a cursor | proposed |
| E8 | Commands catalog for what native clients send first | proposed |
| E9 | Events catalog: Socket.IO events with a schema | proposed |
| I1 | iOS package split: contract (generated), core (runtime), design (primitives), app | proposed |
| I2 | iOS search on Pages + Media | proposed |
| I3 | iOS podcasts on Pages + Media | proposed |
| I4 | iOS Radio on Commands (`POST /api/discovery/music/plan`) + a generated lane in the iOS program | proposed |
| I5 | Program conformance vectors; Swift implementation passes them | proposed |
| I6 | iOS as a remote-control target ([contract](../remote/CONTRACT.md)) | proposed |
| I7 | iOS strings generated from the shell dictionaries | proposed |
| I8 | iOS design tokens generated; primitives named as on the web | proposed |
| I9 | iOS native surfaces backlog, each mapped to a channel | proposed |
| W1 | Web routes split into a screen model and a view | proposed |
| W2 | Web renders server Pages for search, album, artist and podcast show | proposed |
| W3 | Platform-neutral primitive catalog with a web ↔ SwiftUI mapping | proposed |
| W4 | Design tokens from one JSON source; `tokens.css` base layer generated | proposed |
| A1 | Android Auto browse tree from Pages and Sync; then delete `/api/car/*` | proposed |
| A2 | Program conformance vectors in the Android JVM tests | proposed |
| X1 | `/api/discover/feed` and `/api/discover/warm` have no client | found — decide |
| X2 | `docs/IOS.md` and `remote/HANDOFF.md` still say the iOS app was never installed | found — owner: iOS line of work |

## The question

The owner asked (2026-12-08), after the iOS agent reported three gaps it could
not close without a decision:

> - **Podcasts:** the four followed shows appear empty in the app. The API the
>   app and Android Auto use (`/api/car`) only lists downloaded episodes
>   (decided in #300). Streaming them would mean putting
>   `/api/podcasts/stream/<token>` URLs in that API, and those tokens expire
>   after 15 minutes.
> - **Radio Seeds:** tapping a track plays the list of seed tracks, not a
>   radio. A real radio "needs a new engine endpoint".
> - **Search:** the engine has `/api/car/search`, but the app has no search screen.

and asked, as a full-stack engineer would:

1. What the ideal engine looks like for the clearest encapsulation, and a review
   of the API architecture. The owner suspects the backend's orthogonal
   structure is not right.
2. The best architecture for the Swift app so it can be developed and
   maintained next to the web app once it reaches "parity" — which is not
   literal parity, because the native app can do things the web cannot.
3. What the industry does in this situation, how a Solid.js web product and a
   Swift app stay one product over time.
4. Whether the owner's intuition is sound: share **primitives**; if the web UI
   is well encapsulated, recreating it in Swift in a chosen style while keeping
   those primitives should be enough — UI code as "translatable" objects.
5. Whether part of the difficulty is that the web UI is hard for agents to
   understand and is not organised that way.

Scope is deliberately wide: engine, API, apps, components, the differences
between apps (the Android phone library, the desktop engine, products).

## Short answer

- **The intuition is right, at a different level than component code.** What
  can be shared across Solid, SwiftUI and Kotlin is not components but a small
  set of **data primitives** (references, cards, sections, pages, actions,
  playables, the playback program, capabilities) plus two **resources**
  (design tokens, strings). Each is defined once as a schema or a set of test
  vectors; types are generated for every language; each platform draws them
  with its own native components. Translating TSX into SwiftUI is not the goal
  and would not work.
- **The engine's structure problem is real and specific.** Capabilities are
  organised by feature, but the API has grown a client-shaped side door
  (`/api/car/*`) that re-decides library, search, podcasts and radio on its
  own, and the iOS app was built on that side door. All three gaps above come
  from that, not from missing engine features. The Radio plan endpoint already
  exists and Android uses it.
- **Proposed shape:** one rule — *decide on the engine, execute on the device,
  draw natively* — and six API channels: **Session, Sync, Pages, Commands,
  Events, Media**. Every client, including the iOS app, Android Auto and a
  future watch, consumes the same six. The car API becomes a way of drawing
  Pages, not an API.
- **The Swift app** keeps SwiftUI and native playback, and is split into a
  generated contract package, a core runtime package tested on Linux, a design
  package with the same primitive names as the web, and the app. New content
  features arrive as new Pages and section kinds, which the iOS renderer draws
  without new screens.
- **Keeping it in step** is done by machines, not by discipline: generated
  types fail to compile when the contract changes, engine tests validate
  responses against the schema, behaviour vectors run in Vitest, JUnit and
  `swift test`, and each platform declares capabilities so an unimplemented
  feature is hidden rather than broken.

The rest of the document gives the evidence and the plan.

## What exists today

### Clients and runtimes

| Client | UI | Playback runtime | Ships with the engine? | Size |
| --- | --- | --- | --- | --- |
| Web / PWA (`/player/`) | Solid (`ui_web/src/`) | Web Audio, `ui_web/src/stores/` (headless) | yes, served by the engine | ~72,800 TS lines outside tests (all of `ui_web/src/`) |
| Classic web (`/classic/`) | Solid, `ui_web/src/classic/` on the shared shell | shared web runtime | yes | 4,851 of those lines |
| TV (`/tv/`) | Solid, own shell, `ui_web/src/tv/` | shared web runtime | yes | 5,051 of those lines |
| Desktop (Windows) | the engine's `/player/desktop/` in Tauri/WebView2 | web runtime; engine on loopback | engine bundled | `desktop-shell/` |
| Android | the same Solid bundle in a Capacitor WebView, **packaged in the APK** (`ui_web/capacitor.config.json` has no `server.url`) | native Media3: `PlaybackService.kt`, `ProgramQueue.kt`, `ProgramDjSession.kt`, `ProgramMixOutput.kt`, `RemoteCommandLogic.kt`, … | no — lags the engine | 10,460 Kotlin lines, 89 files |
| Android phone library | same bundle, `NativePlayerShell` with a device adapter | same `PlaybackService`, `DeviceLibrary.kt` (local SQLite) | no station at all | part of the above |
| Android Auto | Media3 browse tree, `ProgramCarLibrary.kt` | the Android runtime | no | reads `/api/car/home`, `/api/car/items/`, `/api/car/search` |
| iOS | SwiftUI (`ios/App/`) | `DualDeckPlayer.swift`, `PlayQueue.swift` | no — sideloaded IPA | 4,911 Swift lines, 913 of them tests |
| OpenSubsonic apps | third party | third party | no | `/rest` |
| Agents | none | target devices | no | `/api/agent/*` |

Nobody on the project owns a Mac (`ios/project.yml`); the IPA is built on a
`macos-26` runner and `SoundsibleKit` is tested on Linux with `swift test`.

### The engine API as it is

- 244 route decorators in `shared/` and `player/`, plus the OpenSubsonic
  dispatcher `/<path:method>`. Base and products are separated
  (`shared/components.py`, `shared/main/__init__.py`, `shared/classic/__init__.py`),
  services do not import Flask (`tests/test_layering.py`). This part is sound.
- **Six search endpoints**, each with its own matching: `/api/catalog/search`
  (universal, server-ranked, server-laid-out), `/api/library/search`,
  `/api/car/search` (a substring scan over title, artist and album in
  `shared/main/routes/car.py`), `/api/classic/search`,
  `/api/downloader/youtube/search`, `/api/discovery/podcasts/search`.
- **Four byte endpoints with three credential schemes**:
  `/api/static/stream/<track_id>` (the account's session or token),
  `/api/preview/stream/<video_id>`, `/api/podcasts/stream/<token>` (an HMAC
  token valid 900 s, `shared/main/podcast_preview_token.py`), and `/rest/stream`
  (Subsonic credentials). Three artwork endpoints in the same pattern.
- **Six reads of one account's collection**: `/api/library` (snapshot or
  delta), `/api/library/collection`, `/api/library/saved`,
  `/api/library/favourites`, `/api/library/favourites/entries`,
  `/api/library/saved-entities`.
- **Provider names in paths**: `/api/downloader/youtube/*`,
  `/api/discovery/deezer/<path>` (a Deezer proxy that exists because a browser
  cannot call Deezer), `/api/preview/*/<video_id>`. Catalog entities have no
  identifier of their own: `/api/catalog/album?name=…&artist=…&deezer_id=…`.
- **A client-shaped API**: `/api/car/home`, `/api/car/items/<id>`,
  `/api/car/search`. Its consumers are the iOS app (`SoundsibleClient.swift`)
  and Android Auto (`ProgramCarLibrary.kt`); the web never calls it.
- **Playlist identity is its name**: `playlists(name TEXT PRIMARY KEY)` and
  `playlist_tracks(playlist_name, …)` in `shared/db/schema.py`; routes are
  `/api/library/playlists/<path:name>` and the car tree uses
  `playlist:<url-encoded name>`. Classic playlists use ids
  (`/api/classic/library/playlists/<playlist_id>`).
- **No version negotiation for first-party clients.** The Android APK (with its
  packaged web bundle) and the iOS IPA run against whatever engine they reach.
  Compatibility is handled case by case (one-release wrappers in the remote
  control work). The remote protocol carries `protocol: 1`; nothing else does.
- Socket.IO events (`library_updated`, `favourites_updated`,
  `saved_entities_updated`, `downloader_update`, `downloader_log`,
  `loudness_updated`, `device_updated`, `device_state`, `discovery_feed_ready`,
  …) have no schema.

### Machine-readable contracts that exist

| Contract | Source | Consumers |
| --- | --- | --- |
| DJ and generated-queue responses | `shared/contracts/api/dj.schema.json` | `scripts/api_contract.py` validates engine answers in tests and generates `ui_web/src/lib/generated/djContract.ts` |
| Remote commands | `shared/remote/commands.json` (`protocol: 1`) | engine validator; described there as shared with web and Android |
| Web apps | `ui_web/public/web-apps.json` | Vite build, service workers, `shared/web_apps.py` |

Everything else is written by hand three times: TypeScript types
(`ui_web/src/types/music.ts`), Swift `Codable` structs
(`ios/SoundsibleKit/Sources/SoundsibleKit/Models.swift`), and `org.json`
parsing in Kotlin.

### Behaviour implemented more than once

| Behaviour | Web | Android | iOS | Specified in |
| --- | --- | --- | --- | --- |
| Queue lanes, occurrences, continuation (Autoplay, Radio) | `stores/queue.ts`, `stores/runway.ts` | `ProgramQueue.kt`, `RadioProgram.kt`, `AutoplayProgram.kt`, `MusicContinuation.kt` | `PlayQueue.swift` (no continuation) | [queue contract](../PLAYBACK_QUEUE_CONTRACT.md), prose |
| DJ cue execution and mixing | `stores/dj.ts` (1,683 lines), `lib/audio/mixer.ts` | `ProgramDjSession.kt`, `ProgramMixOutput.kt`, `ProgramDjPlan.kt` | none | [DJ architecture](../dj/ARCHITECTURE.md), `dj.schema.json` |
| Remote command target | `stores/remoteCommands.ts` | `RemoteCommandLogic.kt`, `PlaybackService.kt` | none (publishes state only) | [remote contract](../remote/CONTRACT.md) |
| Media URL and credential handling | browser cookies | `OfflineDataSource.kt`, `PodcastDataSource.kt` (mints a podcast token at every open), `CatalogDataSource.kt` | `StreamAssetLoader.swift` (custom scheme so `AVPlayer` can send a header) | none |
| Strings | `ui_web/src/lib/i18n/shell/{en,es,fr,zh}.ts`, `{name}` placeholders | uses the web bundle | English literals in SwiftUI views | none |
| Design tokens | `ui_web/src/styles/tokens.css` (826 lines) | uses the web bundle | system defaults and one `AccentColor` asset | [design system](../ui/DESIGN_SYSTEM.md), web-oriented |
| Feature availability | `PlayerFeature` (13 values) in `lib/playerPlatform.ts` | supplies the web `features` set | none | none |

## Diagnosis

### D1. The iOS gaps have one cause: a client-shaped API that re-decides

| Gap | What iOS reads | What the web and Android read |
| --- | --- | --- |
| Podcasts empty | `/api/car/items/podcast:<id>` returns only episodes acquired as files ("Only acquired episodes in this account can become native sources", `car.py`) | `/api/podcasts/feeds/<id>/episodes`; playback through `/api/podcasts/enclosure/peek` → `/api/podcasts/stream/<token>`, minted when the stream opens (`PodcastDataSource.kt`) |
| Radio plays the seed list | `/api/car/items/radio` returns library tracks marked `radio_seed` | `POST /api/discovery/music/plan` with a radio intent; Android's `RadioProgram.kt` calls it and fills its generated lane |
| No search | `/api/car/search` exists, library-only substring match | `/api/catalog/search`: library, Deezer, MusicBrainz and YouTube, ranked, with `sections` and `layout` decided by the engine |

The statement that a real radio "needs a new engine endpoint" is not accurate:
the endpoint exists and Android uses it. What iOS lacks is a generated lane in
its own playback program and a way to play plan items that are not files
(previews), which is the media problem again.

`/api/car/*` is a Backend-for-Frontend: an API shaped for one kind of client.
That pattern is legitimate, but this one also **owns decisions** that belong to
the domain (what a search matches, which podcast episodes exist, what a radio
is). Every feature the web gains must then be re-implemented in the car module
for iOS and Android Auto, and in practice it is not. This is what "the
orthogonal structure is not right" looks like in the code: the axis *features*
and the axis *clients* are entangled in one module.

### D2. The API is organised by implementation, not by what a client does

Six searches, four byte endpoints with three credential schemes, six reads of
one collection, provider names in paths, and catalog entities addressed by
name. A web client served by the same engine copes, because it ships in the
same release and its code knows which endpoint to call for what. A client
written later, in another language, by another agent, has to rediscover that
mapping from Python, and the iOS agent did exactly that and landed on the car
API.

### D3. Two audiences share one API without knowing it

The web, Classic, TV and desktop UIs are served by the engine and always match
it. The Android APK (native code *and* its packaged web bundle) and the iOS IPA
do not: they run against whatever engine version they reach. Every endpoint the
Android WebView calls is therefore a long-lived public endpoint, without
versioning or a handshake that tells the app it is too old.

### D4. Contracts are mostly prose

Two machine-readable contracts exist (DJ schema, remote commands) and they work
well: the DJ schema validates engine answers in tests and generates the web types. The rest
of the API, the events and the queue semantics are prose or code. A new client
transcribes them by hand, and drift shows up only as a runtime failure on a
phone.

### D5. Web screens mix data composition, decisions and drawing

The web's *platform* layers are clean: stores are headless, design primitives
are documented and checked (`npm run design:check`), layers are enforced by
`ui_web/src/architecture.test.ts`. The *route* files are not: for example
`main/routes/Album.tsx` (21 KB) fetches the album profile, aborts and retries,
reconciles it with the library ("Membership"), decides what offline means, and
draws the page. To rebuild that screen in Swift an agent must extract those
decisions from TSX first, and two implementations of them will drift. Several
components already separate a pure view (`MusicListRowView`, `ResumeBannerView`,
`metadataEditorView`, `LyricsPanelView`, `DownloadRowView`), so the pattern
exists; it is not the rule for routes.

This is also why the web UI is hard for agents: the answer to "where is the
decision about X made" is spread across `main/routes/`, `main/components/`,
`lib/` (148 files) and `stores/`, and nothing names the unit "screen".

### D6. Playback behaviour is specified in prose and implemented three times

The queue and remote contracts are precise, but they are documents. Web and
Android conform by being tested separately; iOS has only a minimal queue. With
no executable shared cases, "the same behaviour" is checked by reading.

### D7. Strings, tokens and capabilities exist only in web form

The iOS app hard-codes English and uses system styling; it cannot follow a
token or string change on the web. Feature availability is expressed three
ways (the web `PlayerFeature` set, the remote `commands` a device declares,
the engine's installed components) with no common vocabulary.

### D8. Identity gaps that native clients feel first

Playlists are keyed by name, so a rename breaks every stored reference: iOS
browse cache entries, Android Auto media ids, offline bookkeeping, a queue
context. Catalog albums and artists have no stable reference at all. Native
clients cache and persist references; the web reloads and rarely notices.

## Industry practice

What teams with a web product and native apps do, with what it costs:

| Approach | Examples | Fit for Soundsible |
| --- | --- | --- |
| **One UI codebase everywhere** (React Native, Flutter, Compose Multiplatform, Capacitor) | Soundsible's own Android app (Capacitor) | Already used for Android. For iOS it would mean the WKWebView UI with a native runtime, as on Android. It contradicts the goal of a native iPhone experience (Q2). |
| **Native UI per platform on a shared contract and a shared design foundation** | Spotify's Encore: a family of design systems whose mobile and web parts share one foundation of tokens and guidelines ([designsystems.com](https://www.designsystems.com/how-spotifys-design-system-goes-beyond-platforms/)) | The proposal below. |
| **Server-driven UI for content surfaces** | Airbnb's Ghost Platform: screens made of *sections*, *screens* that lay them out, and *actions*, one shared GraphQL schema across web, iOS and Android ([Airbnb Engineering](https://medium.com/airbnb-engineering/a-deep-dive-into-airbnbs-server-driven-ui-system-842244c5f5), [InfoQ](https://www.infoq.com/news/2021/07/airbnb-server-driven-ui)). Music apps' home and browse "shelves" work the same way. | Soundsible already does it for search (`sections` with `layout`) and Discover. The proposal generalises it to content screens only. |
| **Shared business-logic code** (C++, Kotlin Multiplatform, Rust) | Dropbox shared C++ between iOS and Android for years, then stopped: the overhead of tooling, bridging and debugging "ended up being more expensive than just writing the code twice" ([Dropbox Tech](https://dropbox.tech/mobile/the-not-so-hidden-cost-of-sharing-code-between-ios-and-android), [InfoQ](https://www.infoq.com/news/2019/11/mobile-share-code-costs/)) | Rejected for now: Kotlin/Native cannot produce final Apple binaries on Linux ([Kotlin docs](https://kotlinlang.org/docs/native-target-support.html)), Rust for iOS needs the Apple SDK too, and nobody here has a Mac. The bridge is also the place where agents lose the most time. |
| **One Backend-for-Frontend per client** | Coined at SoundCloud (2013, Phil Calçado); SoundCloud later reported that treating a BFF as an extension of the client caused problems in some cases ([SoundCloud](https://developers.soundcloud.com/blog/service-architecture-1), [Calçado](https://philcalcado.com/2015/09/18/the_back_end_for_front_end_pattern_bff.html), [Sam Newman](https://samnewman.io/patterns/architectural/bff/), [InfoQ](https://www.infoq.com/news/2021/09/soundcloud-bff)) | `/api/car/*` is one. The proposal keeps client-shaped *drawing* but moves every *decision* back into the domain. |

Two cautions from the same sources apply directly:

- Server-driven UI is recommended for highly dynamic areas, not as a blanket
  replacement for UI development, and has failed where it became an overly
  configurable "god-protocol" ([Thoughtworks Radar](https://thoughtworks.com/radar/techniques/server-driven-ui)).
  Hence a closed set of section layouts and actions, and no server-driven
  player, queue, DJ workspace or settings.
- Design tokens are routinely generated from one JSON source into CSS, Swift
  and Android resources ([Style Dictionary](https://github.com/amzn/style-dictionary)).
  Components are not generated; each platform builds its own from the tokens.

## Proposal

### The principle: decide on the engine, execute on the device, draw natively

| Responsibility | Where | Already true for | Not yet true for |
| --- | --- | --- | --- |
| **Decide**: what a screen contains, what matches a search, what plays next, which actions apply, how loud, how to mix | Engine | search sections, Discover sections, Autoplay/Radio/DJ plans, DJ cues, loudness, identification | car tree, album membership and other composition in web routes, action availability, the iOS radio |
| **Execute**: play bytes, keep the queue, mix by the cues, keep offline copies, publish state, obey remote commands | Device runtime (TS, Kotlin, Swift) | web, Android | iOS (partly) |
| **Draw**: render primitives with the platform's own components and interaction idioms | Device UI | web, Android (web UI) | iOS (only one generic list) |

Execution stays native on each platform because it touches the platform's
audio, storage and background rules. Drawing stays native because that is the
reason for a native app. Everything that can be decided on the engine is
decided there once.

### Seven primitives and two shared resources

Each primitive has one schema in `shared/contracts/` and generated types for
TypeScript and Swift (Kotlin optional, Q11).

| Primitive | What it is | Today |
| --- | --- | --- |
| **Ref** | The identity of anything a person can open, play, save or send: `"<kind>:<id>"`, stable across renames and source changes. Kinds: `item`, `album`, `artist`, `playlist`, `show`, `episode`, `catalog_album`, `catalog_artist`, `station`; Classic adds `composer`, `work`, `recording`, `performer`. | `item_id` (collection identity, PR #423), car ids such as `playlist:<name>`; playlists and catalog entities lack stable ids (D8) |
| **Card** | How one Ref looks in a list or a grid: `{ref, title, subtitle, artwork, badges, playable?, actions}`. | four shapes: `CarItem`, search rows, discovery rows, `Track` |
| **Section** | A titled group of cards with a closed set of layouts: `rows`, `rail`, `grid`, `grid_round`, `hero`; optional note, `total`, and a Ref to "see all". | catalog search `sections[{id, layout, item_ids, total}]`, Discover sections, car home `sections` |
| **Page** | A screen's content: `{ref, title, header?, sections, cursor?}`. Search, Home, Discover, an artist, an album, a show, a Classic work are Pages. | search response, Discover feed |
| **Action** | A verb applied to a Ref, from a closed list: `play`, `play_next`, `add_to_queue`, `start_radio`, `start_dj`, `save`, `unsave`, `favourite`, `download`, `remove_download`, `keep_offline`, `add_to_playlist`, `not_interested`, `subscribe`, `share`, `open`. The engine says which apply; the client owns the label, icon and gesture. | decided in web components; remote commands use the same dotted-verb style (`transport.play`) |
| **Playable** | What can produce sound: `{ref, duration, loudness, media}` where `media` is a stable engine URL resolved to bytes only when opened. | three byte endpoints, expiring podcast tokens, client-side resolution |
| **Program** | The device's playback state machine: lanes (requests, context, generated), occurrences (`queue_id`), continuation (off, Autoplay, Radio, DJ), position; driven by commands, published as state. | prose contracts + `shared/remote/commands.json`; three implementations |
| *Resource*: **Tokens** | Colours (OKLCH), type scale, spacing, radii, density recipes, motion durations and curves. | `tokens.css` only |
| *Resource*: **Messages** | Localised strings by key with named placeholders. | TS dictionaries only |

**Capability** is the eighth concept and the glue: a named feature (`radio`,
`dj`, `podcasts`, `live`, `downloads`, `offline`, `lyrics`, `remote`, …). The
engine declares what its installed products and configuration offer, the
account's scopes restrict it, each client declares what it implements; a
control is shown only for the intersection. This is the rule the remote
contract already applies to commands ("a controller shows a control only when
the target declares the command"), extended to everything.

### Six channels: the shape of the engine API

Every client needs exactly these, and every feature is exposed through them.

| Channel | Carries | Transport | Replaces or absorbs |
| --- | --- | --- | --- |
| **Session** | sign-in, pairing, tokens; a handshake answering engine version, contract version, products, capabilities, scopes | REST | `/api/auth/*`, `/api/pairing/*`, `/api/components`, version guessing |
| **Sync** | *my* collection: items, sources, playlists, saved entities, favourites, subscriptions, settings, with a cursor for deltas | REST, `ETag` and cursor | the six collection reads |
| **Pages** | *the world*, composed by the engine: home, discover, search, catalog artist and album, podcast show, Classic pages | REST, cacheable | client-side composition, `/api/car/*`, the Deezer proxy for screens |
| **Commands** | mutations and plan requests: save, playlist edits, downloads, plans (radio, autoplay, DJ), feedback, remote device commands | REST `POST`, idempotency key | the scattered mutation routes |
| **Events** | changes and live state: `library.changed {revision}`, download progress, device rows, device state, plan ready | Socket.IO with schemas | current untyped events |
| **Media** | bytes for a Playable and artwork for a Ref, `Range` support, resolved when opened, one credential scheme | HTTP | the four stream endpoints and three artwork endpoints |

Two properties follow:

- **Library screens are computed on the device from Sync** (sorting, filters,
  albums by year) so they work offline, as the web and Android already do.
  **Everything else is a Page.** The line between them is ownership: what the
  account holds is synced, what the world offers is composed.
- **The car API disappears as an API.** Android Auto and a CarPlay browse tree
  (if the entitlement ever becomes reachable) draw Pages with `rows` only and a
  depth limit; Now Playing comes from the Program. A watch is the same.

The public contract (what lagging clients use) gets a version and a handshake
(Q5). Internal endpoints used only by the web the engine serves can keep
changing freely. Android's packaged web bundle is the open problem (Q8).

### Where the engine moves

No rewrite. Flask, gevent, Socket.IO, SQLite and the base/products split stay.

```text
shared/contracts/              schemas (api/, events/), vectors (program/), design tokens — the source of truth
shared/<context>/              per context: pure domain, services, stores, provider adapters  (base)
shared/pages/                  NEW: composes Page documents from services; no Flask
shared/api/v1/                 NEW: the public channels; translates HTTP ↔ services and pages
shared/api/routes/             internal web routes (existing), shrinking over time
shared/main/, shared/classic/  the same inside each product: <context>/, pages/, routes
```

Rules, each one a test in the style of `tests/test_layering.py`:

- Transport imports services and pages; pages import services; services never
  import transport or pages.
- Provider names (YouTube, Deezer, MusicBrainz) live in adapters and in
  provenance fields, never in public paths or in a Ref.
- Every route declares its channel and its audience (`public`, `web`,
  `interop` for `/rest` and agents). A route without a declaration fails CI.
- The car module's decisions move into the services and pages that own them;
  `/api/car/*` stays one release as a wrapper over Pages, then is deleted.

Contexts in the base, grouped by who owns the truth: **identity and access**
(accounts, sessions, tokens, pairing, invites, TV sign-in), **devices and
playback presence** (registry, state publications, remote dispatch, transfer),
**media** (audio pool, streams, artwork, previews, loudness, transcoding),
**acquisition** (download queue, yt-dlp, sync), **collection** (per-account
library). In Soundsible: **catalog** (search, artists, albums, providers),
**listening intelligence** (profile, recommendations, Autoplay/Radio/DJ
plans), **podcasts**, **Live**. Classic is its own product. Interop
(OpenSubsonic, agents, scrobbling) are adapters over the same services. Today
the base is ~100 flat modules whose prefixes (`library_*`, `artwork_*`,
`collection_*`) already name these groups; moving them into packages is
mechanical and optional (Q9).

### The same three layers on every platform

The engine already has *base → products*; the web already has
*platform → shell → products*. The proposal gives every client the same
layering, so an agent who knows one knows where things are in all of them:

| Layer | Engine | Web | Android | iOS |
| --- | --- | --- | --- | --- |
| Contract | `shared/contracts/` | `lib/generated/` (types only, no bundle bytes) | packaged web + native parsing | `SoundsibleContract` (generated) |
| Runtime | services | `stores/`, `lib/audio/` | `PlaybackService` and `Program*` | `SoundsibleCore`: client, sync store, program, media loader, offline |
| Design | — | `design/`, `styles/` | the web's | `SoundsibleDesign`: tokens, `MediaRow`, `MediaCard`, `Rail`, `Section`, `EntityHero`, `ActionBar`, `Chip`, `ProgressRing` |
| Shell | — | `shell/` | the web's + `NativePlayerShell` | app: tab bar, mini player, Now Playing, sheets |
| Product screens | `shared/main/`, `shared/classic/` | `main/`, `classic/`, `tv/` | the web's | Soundsible screens; a separate Classic app later on the same packages |

### Three kinds of screen

| Kind | Examples | Data | Per-platform work |
| --- | --- | --- | --- |
| **Content** | Home, Discover, Search, catalog artist and album, podcast show, Classic composer and work | one Page | none per new page kind: a generic `PageView` draws any Page; a new *section layout* is one renderer per platform |
| **Collection** | Songs, Albums, Artists, Playlists, Favourites, a playlist, downloads on the device | Sync, computed locally | one screen model per platform, specified with vectors |
| **Tool** | Now Playing, queue, DJ workspace, settings, pairing, metadata editor, migration, device sheet | Program, Commands, Session | native per platform, from the behaviour contracts |

### The web side

- **W1 — screen model and view.** Each route becomes `createXScreen()` (signals,
  resources, intents; no JSX, no `api.*` calls outside it) and `XView`
  (composition of `design/` and `shell/` primitives). The screen model is what
  an agent translates to an `@Observable` Swift class; the view is what it
  re-composes with SwiftUI primitives of the same names. An architecture test
  enforces the split for routes that adopt it.
- **W2 — Pages on the web too.** Search, album, artist and podcast show draw the
  engine's Page instead of composing it in the route, so both clients show the
  same content by construction. The UI payload budget applies (`ui_build` gzip
  ceiling): generated types cost nothing at run time, the renderer replaces
  code rather than adding it; measure as the payload memory note describes.
- **W3 — primitive catalog.** `DESIGN_SYSTEM.md` gains a platform-neutral
  anatomy per primitive (parts, states, slots, accessibility) and a mapping
  table to SwiftUI. Interaction idioms stay native: iOS uses context menus,
  swipe actions and sheets where the web uses its own menus.
- **W4 — tokens from JSON.** The base layer of `tokens.css` is generated; the
  derived rules (artwork accent, density recipes) are specified once
  ([accent handoff](../ui/ARTWORK_ACCENT_HANDOFF.md)) and checked with the same
  input/output vectors on both platforms.

### The iOS app

```text
ios/SoundsibleKit/Sources/
  SoundsibleContract/   generated from shared/contracts (Codable, Sendable); never edited by hand
  SoundsibleCore/       session, sync store, Program, media loader, offline, remote target; Foundation only; swift test on Linux
  SoundsibleDesign/     generated tokens; PageView, SectionView, MediaRow, MediaCard, Rail, EntityHero, ActionBar
ios/App/                screens (content via PageView, collection, tool), Apple-framework adapters
```

- `SoundsibleCore` stays free of Apple-only frameworks, as `SoundsibleKit` is
  today, so the runtime and the conformance vectors run on Linux.
  AVFoundation, MediaPlayer and UIKit stay in the app target behind small
  protocols, as `DualDeckPlayer` and `NowPlayingPublisher` already are.
- The three reported gaps become the first slices (Q1): search (I2), podcasts
  (I3) and Radio (I4) exercise Pages, Media, Commands and the generated lane.
- **Native surfaces** the web cannot offer, each consuming the same channels
  (I9): lock screen and Control Center (Program), CarPlay Now Playing
  (Program; browsing stays blocked by the entitlement, see
  [car integration](../../CAR_INTEGRATION.md)), App Intents for Siri and
  Shortcuts (Commands), Home Screen widgets (Sync, Program), a share
  extension that sends a link to the station (Commands: catalog resolve and
  save), background downloads with `URLSession` (Media), AirPlay route picker,
  Spotlight indexing of the library (Sync), DJ mixing on `AVAudioEngine`
  (Program + DJ cues). A watch app later reads the same Program and Pages.
- **Parity** means the same capabilities with the same semantics, checked by
  the vectors and the capability matrix, not the same pixels. This is the
  rule already recorded for Android ("match web features, never web
  workarounds; do it the best native way").

### Android, the phone library and the desktop engine fit the same model

Where the engine runs is a deployment detail once clients speak the channels:

- **Station** — the engine on a server, reached over the network.
- **Desktop engine** — the same engine on loopback (`run.py --desktop-engine`),
  same contract.
- **Android phone library** — no engine: `DeviceLibrary.kt` implements a
  subset of **Sync** and **Media** on the phone, and the client declares a
  smaller capability set (no discovery, radio, DJ, podcasts or Live in this
  cut). Today that subset is expressed through `PlayerPlatform.features`;
  under the proposal it is the same capability vocabulary as everywhere else.
  An iOS phone library would be the same thing on `SoundsibleCore`.
- **A future on-phone engine** would serve the same channels on loopback, and
  no client would change.

### Products

A product contributes Ref kinds, Page kinds, Commands and screens, in its own
schema namespace (`classic.*`). The Classic handoff already decided separate
web, Android and iOS apps on a shared base; under this proposal the Classic iOS
app is another app target on `SoundsibleContract`, `SoundsibleCore` and
`SoundsibleDesign`, with its own screens, exactly as `ui_web/src/classic/` sits
on the shared web platform and shell.

### How the platforms stay in step

| Change | Mechanism | Fails when |
| --- | --- | --- |
| Contract (fields, page kinds, commands) | edit the schema; `scripts/api_contract.py --write` regenerates TS and Swift | `--check` in CI if generated files are stale; pytest if the engine answers outside the schema; Swift and TS compilation if a client uses a removed field |
| Behaviour (queue, continuation, remote commands, accent colour) | edit the JSON vectors in `shared/contracts/program/` | Vitest, JUnit and `swift test` run the same vectors |
| A feature one platform has not built yet | that platform does not declare the capability | nothing breaks; the control is hidden; the capability matrix shows the gap |
| Lagging app against a newer engine | session handshake: contract major version | the app says it needs an update instead of failing screen by screen |
| Design | tokens regenerate; screenshots per platform | web Playwright design spec; iOS screenshots through `scripts/ios_device.sh` |
| Strings | iOS catalogue generated from the shell dictionaries | a missing key fails the generator |

A generated **capability matrix** (capabilities × platforms, from each
platform's declaration) replaces hand-kept parity lists, as
`scripts/android_parity_inventory.py` did for Android against the web.

## Is the "translatable UI" idea a mistake?

No, as long as the thing translated is the right one.

| Translate | How | Verdict |
| --- | --- | --- |
| Data shapes | generated types from one schema | yes — mechanical, zero drift |
| Content of screens | engine Pages drawn by a generic renderer per platform | yes — for content screens, with a closed set of layouts |
| Vocabulary of components | same primitive names and anatomy, native implementations | yes — the translation an agent can do reliably |
| Screen logic | small screen models, specified and tested with vectors | yes — after W1 makes it explicit |
| Behaviour | shared vectors, three native implementations | yes |
| Component code (TSX → SwiftUI) | a compiler or a UI description language | no — the platforms differ in layout, gestures, navigation and accessibility; this is the "god-protocol" failure |
| Runtime code across languages | C++/KMP/Rust bridge | not now — no Mac, and the bridge costs more than writing the runtime twice (Dropbox) |

The more decisions the engine makes, the less there is to translate. With the
proposal, adding a new kind of content (a "Live rooms" shelf, a Classic
"works of this period" page) is engine work plus, at most, one section
renderer per platform.

## Plan

The order puts the end-to-end path first, so the approach is proven on one
screen before anything is migrated in bulk.

**Phase 0 — discussion (P0).** Settle Q1–Q11 and record them under
[decisions](#decisions).

**Phase 1 — contract foundation (engine).**

| Item | Delivers | Acceptance |
| --- | --- | --- |
| E1 | Every route classified: channel, audience, consumers (web, Android, iOS, Auto, interop), fate (keep, move to v1, merge, delete). A test fails for an unclassified route. | 244 routes classified; deletion and merge list reviewed with the owner |
| E2 | `api_contract.py` reads every schema under `shared/contracts/api/`, emits TS and Swift; `--check` in CI | the DJ schema's TS output is byte-identical to today's; the Swift output builds with `swift build` on Linux |
| E3 | `GET` session handshake | iOS and Android read it at connect; a test pins the shape |
| E4 | Media: one URL per Playable, resolved at open, `Range`, one credential scheme usable by `AVPlayer` and head units | an iOS podcast episode listed more than 15 minutes earlier plays; a preview plays from a Radio plan |
| E5 | Pages schema and `shared/pages/` with `search`, `podcast_show`, `artist`, `album`, `home` | responses validated against the schema in pytest; the car home is expressible as a Page |
| E6 | Ref encoding; `playlists.id` with a migration; name routes kept one release | renaming a playlist keeps its Ref |
| E7 | One Sync document with a cursor | the web and Android read it instead of the six collection reads |
| E8 | Commands schema for what I2–I4 send | validated in pytest |
| E9 | Events schema; `library.changed` carries the revision to pull | Socket.IO payloads validated in tests |

**Phase 2 — iOS on the contract.** I1 (package split), then I2 search, I3
podcasts, I4 Radio as the first slices; I5 conformance vectors; I6 remote
target; I7 strings; I8 tokens and primitives; I9 native surfaces one by one.

**Phase 3 — web alignment.** W1 screen-model/view split starting with Search,
Album, Artist and PodcastShow; W2 those routes draw Pages; W3 primitive
catalog; W4 generated token layer (no visual change: design screenshots
unchanged).

**Phase 4 — Android alignment.** A1 Android Auto from Pages and Sync, then
`/api/car/*` deleted after one release with both apps migrated; A2 vectors in
the JVM tests; Q8 settled.

Every implementation item follows the repository rules: its own branch and
pull request, one impact label, all checks green on the latest head.

## Open decisions

| # | Question | Options | Recommendation |
| --- | --- | --- | --- |
| Q1 | The three iOS gaps | (a) build them as the first slices of the new contract; (b) patch `/api/car/*` now (stream tokens in the tree, a radio node, a search screen on car search) and migrate later | **Decided (a)**, see [decisions](#decisions). |
| Q2 | iOS UI technology | (a) SwiftUI, native runtime (today); (b) Capacitor with the web UI and a native runtime, as Android | **Decided (a)**, see [decisions](#decisions). |
| Q3 | How far the engine drives screens | (a) Pages for content screens only; (b) also collection and tool screens | (a): collection screens must work offline; tool screens are interaction-heavy. |
| Q4 | Schema toolchain | (a) extend the repository's own generator (`scripts/api_contract.py`); (b) OpenAPI 3.1 with third-party generators | (a): already in CI, no Java or Node dependency on the iOS path; an OpenAPI export can be produced from the same schemas for agents and third parties. |
| Q5 | Versioning the public contract | (a) `/api/v1/` prefix plus handshake, additive changes within a major, removals after one release; (b) version header on existing paths | (a): it separates the public contract from internal web routes physically. |
| Q6 | Media credential for `AVPlayer` and head units | (a) a per-device media token in the URL, revoked with the device; (b) header through a resource loader (today's `StreamAssetLoader.swift`) plus short-lived signed URLs | (a) removes the resource loader and the token minting at every open; needs a security review of tokens in URLs (logs, referers). |
| Q7 | Source of strings | (a) the TS shell dictionaries stay the source, exported to an Apple string catalogue; (b) move the source to JSON (ICU) and generate TS | (a): no web change and no payload change. |
| Q8 | Android's packaged web bundle lags the engine | (a) a compatibility window for every internal endpoint it calls; (b) load the UI from the station when connected, keep the packaged UI for the phone library and offline start; (c) Android's web bundle uses only v1 for data | Owner narrowed it to (b) or (c) on 2026-12-09. [Analysis](#q8-analysis-androids-packaged-web-bundle): **(c)**, with (a) as the rule while the web data layer moves to v1; (b) rejected in both of its forms. Awaiting confirmation. |
| Q9 | Engine regrouped into context packages | (a) yes, by mechanical moves guided by the import graph; (b) keep the flat modules | (a), after E1, as pure-move commits; it is what lets an agent find a context by folder. |
| Q10 | Collection screens on native | (a) computed on the device from Sync; (b) Pages from the engine | (a): offline, instant filters. |
| Q11 | Kotlin generation | (a) generate Kotlin too; (b) Android native keeps hand parsing for its small set | (b) until Android native grows beyond the Program and Auto. |

## Decisions

| Date | # | Decision | Consequences |
| --- | --- | --- | --- |
| 2026-12-09 | Q1 | The iOS podcast, Radio and search gaps are built directly on the new contract. `/api/car/*` gets no new features. | I2–I4 wait for the contract pieces they use: E2 (Swift output), E3 (handshake), E4 (media), E5 (`search` and `podcast_show` Pages), E8 (the plan command). `/api/car/*` stays as it is for Android Auto until A1. |
| 2026-12-09 | Q2 | The iOS app stays SwiftUI with a native runtime, to use everything the platform offers: performance, Liquid Glass, system integration. | The deployment target is already iOS 26 (`ios/project.yml`), so Liquid Glass and the current SwiftUI APIs need no fallback. `SoundsibleDesign` (I8) uses system materials and controls for chrome (tab bar, mini player, sheets, menus) and the shared tokens for content (type scale, spacing, artwork, accents); the W3 mapping table records, per primitive, where iOS follows the system instead of the web's look. Large lists use lazy SwiftUI containers with artwork decoded off the main thread; their scrolling is measured on the device, not assumed. |

### Q8 analysis: Android's packaged web bundle

Measured on `docs/platform-architecture` at `cb316f13` (code identical to
`main` at `1dbe024d`).

**What the Android app is today.** The APK packages the Solid bundle and runs
it at `https://localhost` (`ui_web/capacitor.config.json` has no
`server.url`). The bundle never talks to the network itself: every REST call
goes through the native `SoundsibleEngine` plugin (`main/mobile/engine.ts` →
`EnginePlugin.request`), events arrive through the same plugin, and artwork
through `/__engine/<generation>/…`, which `MainActivity.kt` serves from native
code. The session cookie exists only in native code. `MainActivity.kt` states
the boundary: "Remote pages, embeds and images cannot inherit credentials or
access the bridge." The bridge gives the page playback, offline copies, the
phone library, file import, clipboard and the engine transport.

**How much of the web API the APK depends on.** Following imports from
`main/mobile/main.tsx` and `main/main.tsx` (the method of
`scripts/android_parity_inventory.py`): the Android entry reaches 433 files,
393 of them shared with the browser entry's 400, and both contain the same 111
`/api/…` path literals. Every endpoint the web app calls is called by an APK
that may be several releases old. `ui_web/src/lib/api.ts` changed in 35
commits between 2026-10-09 and 2026-12-08, and 12 releases were tagged between
2026-11-26 and 2026-12-08, so an APK more than a few days old is running
against an engine whose web API has moved.

**(b) Load the UI from the station.** Two ways to do it, both rejected:

- *Point the WebView at the station* (Capacitor `server.url` or navigating to
  the station origin). The station's page would receive the native bridge.
  Today a station may be plain HTTP on a private network
  (`EnginePlugin.configure` accepts it), so anyone on that network who can
  alter the page would reach the phone library, import and offline copies
  through the bridge. It reverses the boundary `MainActivity.kt` enforces.
  Capacitor documents `server.url` as meant for live-reload during
  development, "not intended for use in production"
  ([Capacitor configuration](https://capacitorjs.com/docs/v5/config)). It
  also does not remove the packaged bundle: the phone library and an offline
  start still need it, so the app would carry two UI versions.
- *Download the station's bundle, verify it and run it locally* (the
  "live update" pattern). This keeps the boundary only if the bundle is
  verified against a release signature whose public key is in the APK, not
  merely served by the station: `release.yml` would have to sign the web
  bundle. And the downloaded bundle calls the native plugins of the installed
  APK: 19 commits touched `*Plugin.kt` between 2026-10-09 and 2026-12-08, so a
  bundle could run only on an APK whose plugin interface it was built for,
  and the app falls back to its packaged bundle otherwise. The version gap
  moves from bundle↔engine to bundle↔plugins; it does not go away, and the
  app gains download, storage, signature checks and rollback.

**(c) The packaged bundle speaks only the versioned contract.** The bundle
stays in the APK, so the security boundary, offline start and the phone
library are unchanged. Version gaps are handled the way iOS will handle them:
the session handshake (E3) says which contract versions the engine accepts,
changes within a major version are additive, the app hides capabilities the
engine does not offer (an APK newer than its station), and an APK older than
the oldest accepted major shows "update the app" instead of failing screen by
screen. Because the APK reaches nearly all of the web code, (c) means in
practice that the web app's data layer moves to v1 — which is where the
proposal takes it anyway (W2, E7, E8). It is the only option that ends with
one contract for every client.

**Recommendation.** (c), done in this order:

1. E1 marks every route the Android entry reaches as `public` (all 111 path
   literals today).
2. E3 ships the handshake; the APK sends its contract version and the engine
   answers whether it accepts it.
3. Until those routes have v1 replacements, (a) is the rule for them: a
   change is additive, and a removal keeps a one-release wrapper, as the
   remote-control work did for `/api/playback/remote-command`.
4. A CI check, built on the reachability of `android_parity_inventory.py`,
   fails when Android-reachable web code calls a route that is not `public`.
   When every reachable call is v1, the wrappers rule ends.

Open within Q8: how many releases a major version stays accepted, and whether
the APK should also refuse to start a station-connected session against an
engine *older* than its own minimum.

## Findings outside the plan

- **X1.** `/api/discover/feed` and `/api/discover/warm`
  (`shared/main/routes/discovery_graph.py`) have no client in the web, Android
  or iOS; only `tests/test_discover_feed_route.py` calls them. Discovery item
  D6 kept them "for external callers", and none is documented. Candidate for
  deletion (the expansion functions the Discover feed uses stay).
- **X2.** `docs/IOS.md` ("Never installed or run on a device"),
  `docs/CAR_INTEGRATION.md` and `remote/HANDOFF.md` ("Native iOS: out of scope:
  never installed. The PWA is the iPhone client") are out of date since the
  first install on 2026-12-08 ([iOS development](../ios/DEVELOPMENT.md)). The
  iOS line of work should restate what has been verified on the device.

## Iteration log

| Date | Change |
| --- | --- |
| 2026-12-08 | First proposal: diagnosis of the engine API, the clients and the iOS gaps on `1dbe024d`; principle, primitives, channels, platform layering, plan, open decisions Q1–Q11. |
| 2026-12-09 | Owner decided Q1 (iOS gaps on the new contract) and Q2 (SwiftUI); consequences recorded. Q8 narrowed to (b) or (c) and analysed: recommendation (c) with (a) as the transition rule, (b) rejected in both forms. |

## Sources

- Airbnb Engineering, [A Deep Dive into Airbnb's Server-Driven UI System](https://medium.com/airbnb-engineering/a-deep-dive-into-airbnbs-server-driven-ui-system-842244c5f5); InfoQ, [Airbnb's server-driven UI](https://www.infoq.com/news/2021/07/airbnb-server-driven-ui).
- Dropbox Tech, [The (not so) hidden cost of sharing code between iOS and Android](https://dropbox.tech/mobile/the-not-so-hidden-cost-of-sharing-code-between-ios-and-android); InfoQ, [summary](https://www.infoq.com/news/2019/11/mobile-share-code-costs/).
- SoundCloud, [Service Architecture — Part 1: Backends for Frontends](https://developers.soundcloud.com/blog/service-architecture-1); Phil Calçado, [The Back-end for Front-end Pattern](https://philcalcado.com/2015/09/18/the_back_end_for_front_end_pattern_bff.html); Sam Newman, [Backends For Frontends](https://samnewman.io/patterns/architectural/bff/); InfoQ, [SoundCloud BFF](https://www.infoq.com/news/2021/09/soundcloud-bff).
- Kotlin, [Kotlin/Native target support](https://kotlinlang.org/docs/native-target-support.html).
- Thoughtworks Technology Radar, [Server-driven UI](https://thoughtworks.com/radar/techniques/server-driven-ui).
- Figma / designsystems.com, [How Spotify's design system goes beyond platforms](https://www.designsystems.com/how-spotifys-design-system-goes-beyond-platforms/).
- [Style Dictionary](https://github.com/amzn/style-dictionary).
- Capacitor, [Configuration](https://capacitorjs.com/docs/v5/config) (`server.url`); Capawesome, [The right way to update your Capacitor app remotely](https://capawesome.io/blog/the-right-way-to-update-your-capacitor-app-remotely/).
