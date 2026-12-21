# Platform architecture handoff (2026-12-08)

How the engine, its API and every Soundsible client (web, Android, iOS, desktop,
TV, car, third parties) should fit together so that a feature is defined once
and reaches each platform with the least per-platform work. It started as a
proposal; the owner closed its open decisions on 2026-12-09. Where the
proposal text and the [decisions](#decisions) table differ, the table wins.
Update the status table, the decisions and the iteration log as items change.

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

The original inventory and measurements were taken on `main` at `1dbe024d`.
The [iPhone walkthrough](#native-player-product-primitives) records its own baseline.

## Status

| # | Item | Status |
| --- | --- | --- |
| P0 | Agree on the principle, the primitives and the channels ([proposal](#proposal)); answer Q1–Q11 | done 2026-12-09 — all decisions recorded under [decisions](#decisions) |
| E1 | Classify every engine route by channel, audience, consumers and fate; Android-reachable routes become contract v0 with a CI check (Q8); delete the X1 routes | done 2026-12-09 — `shared/contracts/routes.json`, `scripts/route_catalog.py`, `tests/test_route_catalog.py`; see [contract](CONTRACT.md#the-route-catalog) |
| E2 | One schema toolchain: extend `scripts/api_contract.py` to several schema files and to Swift output | done 2026-12-09 — `scripts/contract/` (schema, TypeScript, Swift); DJ TypeScript byte-identical; Swift emits the contracts used by iOS, including its two remote event payloads; route responses declared in the catalog |
| E3 | Session handshake: engine version, contract majors served, products, capabilities, scopes | done 2026-12-09 — `GET /api/session`, `X-Soundsible-Contract`, `shared/contract_versions.py`, `shared/capabilities.py`, `ComponentSpec.capabilities`; clients read it in W2 (Android bundle) and I1 (iOS) |
| E4 | Media channel: one stable byte endpoint per playable reference, resolved when opened; per-device read-only media key (Q6) | done 2026-12-09 — `/api/v1/media/<ref>`, `/<ref>/artwork`, `/image/<id>`; `POST /api/v1/session/media-key`; `media_keys` bound to the minting credential; redaction in logging and telemetry; security review in [CONTRACT.md](CONTRACT.md#security-review-e4) |
| E5 | Pages channel: `Page` / `Section` / `Card` / `Action` schema and `shared/pages/` | done 2026-12-09 — `pages.schema.json`, `shared/pages/` (model, registry), `shared/main/pages/` (home, search, catalog artist and album, show), `/api/v1/pages/*`; catalog profiles moved to `shared/main/catalog/profiles.py`; see [contract](CONTRACT.md#pages) |
| E6 | References: one encoding for every kind; playlists get a stable id | done 2026-12-09 — `shared/refs.py` (kinds, products register theirs, `opaque` ids); `settings.playlist_ids` held by `LibraryMetadata`, `replace_library` and a one-time upgrade; a rename keeps the Ref |
| E7 | Sync channel: one collection document with a cursor | done 2026-12-09 — `GET /api/v1/sync`, `sync.schema.json`, `shared/main/collection/sync.py` (also behind `/api/library/collection`); the web library store and bookmarks read it when the handshake serves major 1 (`ui_web/src/lib/contract.ts`), and the v0 reads otherwise; see [contract](CONTRACT.md#sync) |
| E8 | Commands catalog for what native clients send first | done 2026-12-09 — `POST /api/v1/commands/<verb>`, `commands.schema.json`, `shared/commands/` (vocabulary, registry, idempotency receipts), `shared/main/commands.py` (Soundsible's handlers); the v0 mutation routes and the commands call the same services (`saved_songs`, `playlists`, `catalog_acquisition`, `podcast_subscriptions`, `download_pump.enqueue`); see [contract](CONTRACT.md#commands) |
| E9 | Events catalog: Socket.IO events with a schema | done 2026-12-09 — `shared/contracts/events/events.schema.json` (`ServerEvents`, `ClientEvents`, `EventAcks`); every emitted payload validated in every test (`tests/conftest.py`), names held to the code (`tests/test_events.py`); collection events carry the sync cursor, and the web and Android bundle skip a pull for a cursor they hold; see [contract](CONTRACT.md#events) |
| E10 | Base modules moved into context packages (Q9) | done 2026-12-10 — context moves are separate commits. `tests/test_layering.py` checks the base and product boundaries. |
| I1 | iOS package split: contract (generated), core (runtime), design (primitives), app | done 2026-12-10 — `SoundsibleContract`, `SoundsibleCore` and `SoundsibleDesign` are SwiftPM products; the app reads the station handshake and shows the update required by its verdict. Swift 6.3 on Linux passes 73 tests with warnings treated as errors; the Apple SDK archive passed in [PR #622 CI](https://github.com/Arzuparreta/soundsible/actions/runs/48759822800). |
| I2 | iOS search on Pages + Media | implemented 2026-12-10 — debounced native search renders station sections and opens the same catalog artist and album Pages. The player opens stable Media URLs with the device media key. Apple SDK archive passed in PR #622. Physical acceptance is tracked below. |
| I3 | iOS podcasts on Pages + Media | implemented 2026-12-10 — Home opens followed shows, the show loads episode pages with their cursor, and the episode plays through Media. Follow, unfollow and station downloads use typed Commands. Apple SDK archive passed in PR #622. Physical acceptance is tracked below. |
| I4 | iOS Radio on Commands + a generated lane in the iOS program | implemented 2026-12-10 — native Radio uses `POST /api/v1/commands/plan`. Upcoming recommendations occupy a generated lane behind requests and context; Stop removes that lane's future occurrences. Apple SDK archive passed in PR #622. Physical acceptance is tracked below. |
| I5 | Program conformance vectors; Swift implementation passes them | done 2026-12-10 — shared queue vectors check request placement, repeated recordings, and stopping Radio while a recommendation plays. Swift and Vitest exercise their production queue operations. |
| I6 | iOS as a remote-control target ([contract](../remote/CONTRACT.md)) | implemented 2026-12-10 — authenticated Socket.IO registration for the native transport commands, repeat and shuffle, and stopping Radio. State is published with an instance sequence and acknowledged with the station revision. Apple SDK archive passed in PR #622. Cross-device acceptance is pending. |
| I7 | iOS strings generated from the shell dictionaries | done 2026-12-10 — `scripts/ios_strings.mjs` exports the shell labels and station Page messages used by iOS to `Station.xcstrings`; iOS CI checks the generated file and placeholder signatures. |
| I8 | iOS design tokens generated; primitives named as on the web | implemented 2026-12-10 — shared palettes and density in Swift, shared PageView, MediaRow and MediaCard roles, accent vectors, artwork downsampling. Apple SDK archive passed in PR #622. Physical validation is tracked below. |
| I9 | iOS native surfaces backlog, each mapped to a channel | done 2026-12-10 — [native surfaces backlog](#native-ios-surfaces-backlog) records ownership, channel and remaining evidence. |
| I10 | Find something, play it, and return on iOS | implemented 2026-12-11. The [iPhone acceptance](#first-slice-and-acceptance) covers the online flow and playback from the cached collection after a disconnected launch. |
| I11 | Request, inspect and edit upcoming playback on iOS | implemented 2026-12-11 over the existing Program, with shared queue section policy. [Queue acceptance](#ios-queue-acceptance) records the remaining device checks. |
| I12 | Manage songs, favourites, bookmarks and playlists on iOS | implemented 2026-12-11 through Pages, Sync and Commands. [Collection acceptance](#ios-collection-acceptance) records the device checks. |
| I13 | Discover music and new releases on iOS | implemented 2026-12-11. [Discovery acceptance](#ios-discovery-acceptance) covers recommendations, Release Radar, Home New Releases and undoable feedback. Physical verification is pending. |
| I14 | Find, follow and resume podcasts on iOS | [Podcast acceptance](#ios-podcast-acceptance) covers the directory, charts, show actions and local listening progress. |
| I15 | Read and navigate Now Playing lyrics on iOS | [Lyrics acceptance](#ios-lyrics-acceptance) covers timed and plain lyrics, seeking and station compatibility. |
| I16 | Continue normal iOS playback with Autoplay | Implemented. The [parity acceptance](#ios-autoplay-downloads-and-search-acceptance) covers the contextual Up Next toggle, station planning and priority of queued tracks. |
| I17 | Calibrate and reset lyrics timing on iOS | Implemented through a rendition-addressed write. [Lyrics acceptance](#ios-lyrics-acceptance) covers station compatibility, persistence and permissions. |
| I18 | Manage station download jobs on iOS | Implemented in Settings. The [parity acceptance](#ios-autoplay-downloads-and-search-acceptance) covers the account queue, job actions and refresh recovery. |
| I19 | Reopen and remove recent music searches on iOS | Implemented. The [parity acceptance](#ios-autoplay-downloads-and-search-acceptance) covers submission, recall, privacy controls and offline access. |
| I20 | Filter locally projected collections on iOS | Implemented. The [parity acceptance](#ios-autoplay-downloads-and-search-acceptance) covers offline matching and playback from the filtered list. |
| I21 | Browse library albums on iOS | Implemented from the account's Sync snapshot. See [Library and Settings acceptance](#ios-library-and-settings-acceptance). |
| I22 | Browse library artists on iOS | Implemented from the account's Sync snapshot, including credited performers. See [Library and Settings acceptance](#ios-library-and-settings-acceptance). |
| I23 | Choose the built-in appearance on iOS | Implemented with native System, Light and Dark settings. See [Library and Settings acceptance](#ios-library-and-settings-acceptance). |
| I24 | Choose the Now Playing accent source on iOS | Implemented with the shared artwork accent policy. See [Library and Settings acceptance](#ios-library-and-settings-acceptance). |
| I25 | Set the account's default Autoplay on iOS | Implemented with a typed station command. See [Library and Settings acceptance](#ios-library-and-settings-acceptance). |
| I26 | Sort and filter Library Songs on iOS | Implemented with the shared song-order policy and station file filter. See [Library and Settings acceptance](#ios-library-and-settings-acceptance). |
| I27 | Reorder library playlists on iOS | Implemented over Sync and a typed command with an expected order. See [Library and Settings acceptance](#ios-library-and-settings-acceptance). |
| I28 | Manage recommendation learning on iOS | Implemented with a typed account settings read and Commands. See [Library and Settings acceptance](#ios-library-and-settings-acceptance). |
| I29 | Choose playlist artwork on iOS | Implemented through Sync, Media and the existing playlist command. See [Library and Settings acceptance](#ios-library-and-settings-acceptance). |
| I30 | Change the podcast directory country from iOS Settings | Implemented through the Session and Commands channels. See [Podcast acceptance](#ios-podcast-acceptance). |
| I31 | Filter music search results by category on iOS | Implemented. See [search acceptance](#ios-search-episode-and-playlist-acceptance). |
| I32 | Find episodes and filter station downloads within a podcast show on iOS | Implemented over Pages and Sync. See [podcast show acceptance](#ios-search-episode-and-playlist-acceptance). |
| I33 | Duplicate station playlists on iOS | Implemented through a shared playlist Command. See [playlist acceptance](#ios-search-episode-and-playlist-acceptance). |
| I34 | Sort and filter Library Albums on iOS | Implemented over cached Sync album data and shared browse rules. See [album, metadata and downloader acceptance](#ios-album-metadata-and-downloader-acceptance). |
| I35 | Edit station song metadata and cover art on iOS | Implemented with file-addressed writes and the same station operations as the web editor. See [album, metadata and downloader acceptance](#ios-album-metadata-and-downloader-acceptance). |
| I36 | Manage station downloader preferences on iOS | Implemented with an administrator-scoped settings read and write. See [album, metadata and downloader acceptance](#ios-album-metadata-and-downloader-acceptance). |
| I37 | Search YouTube and open an exact video on iOS | Implemented over Search Pages and the station's shared YouTube lookup. See [native search, sharing and pairing acceptance](#ios-search-sharing-and-pairing-acceptance). |
| I38 | Share songs from iOS | Implemented in the system share sheet over the public track link and text formats shared with web and Android. See [native search, sharing and pairing acceptance](#ios-search-sharing-and-pairing-acceptance). |
| I39 | Manage an account's paired devices on iOS | Implemented through a Session read and a revocation Command. See [native search, sharing and pairing acceptance](#ios-search-sharing-and-pairing-acceptance). |
| I40 | Manage copies downloaded to the iPhone | Implemented through the local offline index and background transfer journal. See [offline, device playback and catalog download acceptance](#ios-offline-device-playback-and-catalog-download-acceptance). |
| I41 | Send a song from iOS to another playback device | Implemented through the station's remote `play.tracks` command. See [offline, device playback and catalog download acceptance](#ios-offline-device-playback-and-catalog-download-acceptance). |
| I42 | Choose a version for an ambiguous catalog download on iOS | Implemented over catalog acquisition through typed Commands. See [offline, device playback and catalog download acceptance](#ios-offline-device-playback-and-catalog-download-acceptance). |
| I43 | Learn from listening on iOS | Implemented through a typed account-scoped input to the existing Discovery signal service. See [iOS listening acceptance](#ios-listening-acceptance). |
| I44 | Full iOS SwiftUI feature parity (onboarding, Settings & admin, Scrobble, Subsonic, library migration, 60fps karaoke lyrics, Custom Theme Studio, multi-stage DJ, Connect transfer/control, deep links, Siri App Intents, Spotlight) | Implemented on `feat/ios-complete-parity` across `SoundsibleContract`, `SoundsibleCore`, `SoundsibleDesign`, and `ios/App/` with shared policies and 4-locale generated strings; physical iPhone acceptance and CI validation tracked below. |
| I46 | Siri: App Shortcuts that play playlists, artists, albums, library shelves and podcasts by name, search and play, Radio, DJ and Favourites, in the four app languages, working from a background launch and offline | Implemented on `feat/ios-siri`. See [Siri on iOS](../ios/SIRI.md). Voice acceptance on the iPhone is pending. |
| W1 | Web routes split into a screen model and a view | done 2026-12-10 — Search, Album, Artist and PodcastShow keep resources and intents in `*Screen.ts`; the routes draw with the existing primitives. The module boundary test checks the four routes. |
| W2 | Web renders server Pages for search, album, artist and podcast show | done 2026-12-10 — the four screen models read typed Pages on v1 stations and adapt them to the shared web views. The previous major remains available to older clients. Direct Page rendering and the remaining TV reads are tracked below. |
| W3 | Platform-neutral primitive catalog with a web ↔ SwiftUI mapping | done 2026-12-09 — platform-neutral anatomy, states, accessibility, Web ↔ SwiftUI mapping (including native iOS 26 chrome idioms), `SectionLayout` rendering rules and all 16 `pages.Action` placements in [design system](../ui/DESIGN_SYSTEM.md#platform-neutral-primitive-catalog-web--swiftui) |
| W4 | Design tokens from one JSON source; `tokens.css` base layer generated | done 2026-12-09 — `shared/contracts/design/tokens.json` (100 tokens), `scripts/design_tokens.py` (`--write` / `--check`, cycle detection, `resolve`), `ui_web/src/styles/generated/baseTokens.css`, `shared/contracts/design/accent_vectors.json`, `tests/test_design_tokens.py`; see [contract](CONTRACT.md#design-tokens) |
| A1 | Android Auto browse tree from Pages and Sync, on Kotlin types generated by `api_contract.py` (Q11); retire `/api/car/*` with its compatibility major | implemented 2026-12-10 — Android Auto's v1 station reads use generated Kotlin models and Media paths. The old routes are marked replaced and remain part of v0. Kotlin/JUnit decoding and projection, the Android build, and all eight API 36 emulator shards passed in PR #622. |
| A2 | Program conformance vectors in the Android JVM tests | done 2026-12-10 — the same vectors run against the index operations used by `ProgramQueue` and `RadioProgram`. |
| X1 | `/api/discover/feed` and `/api/discover/warm` have no client | done 2026-12-09 — deleted with the `discover_seed_ready` event and the request-subscriber path only they used |
| X2 | `docs/IOS.md`, `docs/CAR_INTEGRATION.md` and `remote/HANDOFF.md` still say the iOS app was never installed | done 2026-12-10 — describe the recorded iPhone run and the still-unverified CarPlay and AltStore PAL paths. |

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
  token valid 900 s, `shared/main/podcasts/preview_token.py`), and `/rest/stream`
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

- **Library collections are computed on the device from Sync** (sorting,
  filters, albums by year) so they work offline. The engine composes catalog
  and editorial content in Pages. A destination can use both, as explained
  under [product primitives](#native-player-product-primitives).
- **The car API disappears as an API.** Android Auto and a CarPlay browse tree
  (if the entitlement ever becomes reachable) draw Pages with `rows` only and a
  depth limit; Now Playing comes from the Program. A watch is the same.

The public contract (what lagging clients use) gets a version and a handshake
(Q5). Internal endpoints used only by the web the engine serves can keep
changing freely. The routes Android's packaged web bundle reaches are public
(contract v0) until that bundle reads v1 (Q8).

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

Use these categories to identify the primary data and behaviour a screen
needs. The destination, selected scope and back stack follow the
[product primitives](#native-player-product-primitives).

| Kind | Examples | Primary input | Per-platform work |
| --- | --- | --- | --- |
| **Content** | Home, Discover, Search, catalog artist and album, podcast show, Classic composer and work | Pages | Reuse the section renderers. Define the destination, states and actions for each new user flow. |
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
  (Program; a CarPlay app is not planned, see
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

### Native iOS surfaces backlog

| Surface | Channel or runtime | State |
| --- | --- | --- |
| Lock screen and Control Center | Program through MediaPlayer | Metadata and transport implemented. Exercise artwork, interruptions, and queue boundaries after the platform migration. |
| AirPlay | Program through the system route picker | Implemented. Confirm an actual route handoff. |
| CarPlay Now Playing | Program through MediaPlayer | Native publishing implemented. Head-unit testing pending. |
| CarPlay browsing | Pages, Sync, Media | Not planned (2026-12-19): the entitlement needs the paid Apple Developer Program, which the project does not pay for. Car browsing goes through Siri. |
| Siri and Shortcuts | Sync names, Pages search and podcast shows, Program actions and station Commands through App Intents | Implemented (I46): ten App Shortcuts with named parameters, more actions in Shortcuts, background launch without a scene. Voice acceptance on the iPhone is pending; see [Siri on iOS](../ios/SIRI.md). |
| Widgets | Sync and Program snapshots | Backlog. Store account-scoped summaries for the extension. |
| Share extension | Commands for resolving or saving the shared link | Backlog. Pairing and account isolation need extension-level acceptance. |
| Background downloads | Media and the offline index | The app schedules collection copies in a background URLSession and persists pending transfers across relaunch. Physical acceptance of locked and suspended transfers is pending. |
| Spotlight | Sync | Backlog. Retire index entries on collection removal and unpair. |
| Native DJ mixing | Program, Commands and DJ cues | Backlog. Validate cues and audio rendering before advertising DJ. |
| Watch app | Pages and Program | Backlog after the phone's media controls and content navigation. |

### Native player product primitives

The first slice is **find something, play it, and return**. It covers entering
the app, opening an entity, starting playback and moving between the source,
mini player and Now Playing. Queue editing follows as a separate user flow
over the same Program.

#### Evidence from the iPhone

On 2026-12-11, the physical iPhone ran the [PR #622 archive](https://github.com/Arzuparreta/soundsible/actions/runs/48759822800)
at `6e1ce745`. The source paths below were also inspected on `main` at
`cbad61a0`.

| Walkthrough | Observed on the phone | Current source |
| --- | --- | --- |
| Launch → Library → All Tracks | The app starts in a text directory of six entries. All Tracks omits the covers that Home shows for the same music. An empty mini-player capsule appears before playback. | [RootView](../../../ios/App/Views/RootView.swift), [BrowseView](../../../ios/App/Views/BrowseView.swift), [SyncCollection](../../../ios/SoundsibleKit/Sources/SoundsibleCore/SyncCollection.swift) |
| Home → followed show, then Library → Podcasts → same show | Home opens the show with artwork and an episode list. Library opens the same named show with “No downloaded episodes.” The list of shows already carries a `show:` Ref in Sync, but the Library path creates a separate `podcast:` browse node and filters the station's files. | [Sync show refs](../../../shared/main/collection/sync.py), [SyncCollection](../../../ios/SoundsibleKit/Sources/SoundsibleCore/SyncCollection.swift), [ContentPageScreen](../../../ios/App/Views/ContentPageScreen.swift) |
| Home → a song with artwork → Now Playing | Playback advanced. The mini player showed title and artist without the cover. The expanded player also omitted the cover. It loads an artwork seed for its accent colour. | [RootView](../../../ios/App/Views/RootView.swift), [NowPlayingView](../../../ios/App/Views/NowPlayingView.swift), [PlayerModel](../../../ios/App/Model/PlayerModel.swift) |

These observations cover the online navigation and player presentation of that
build. Offline playback and playback under interruption have their own acceptance
work.

#### Ownership and invariants

Use the existing wire types and resolve them into client screen models. The
names below describe responsibilities. Native types belong where their state
and decisions are owned.

| Primitive | Owner and meaning | Required behaviour |
| --- | --- | --- |
| **Entity identity** | The engine owns the opaque [Ref](CONTRACT.md#references). Sync and Pages can refer to the same entity. | Open the same followed show by its `show:` Ref from either entry. Keep recording, exact file and playback occurrence distinct. A repeated recording in a playlist can have two occurrences, and an exact file selection keeps its `file:` Ref. |
| **Destination, scope and origin** | The client owns the route and navigation history. The destination identifies a collection, entity or tool. Scope says which items it shows. Origin holds the previous destination and its reading position. | A show has one detail destination at the same scope. “Downloads” identifies a filtered scope and distinguishes files on this device from files on the station. Cached or unavailable data is a load state of that scope. Opening a detail or the player preserves the origin, including its query and scroll position. |
| **Media presentation and actions** | A screen model projects the relevant Page card, Sync item or current occurrence into the view. Use the existing [MediaRow, MediaCard and artwork anatomy](../ui/DESIGN_SYSTEM.md#primitive-anatomy-and-mapping). | Carry the Ref or occurrence identity, title, credit, artwork reference or fallback, applicable status and actions. Share the artwork loading and fallback path across the iOS list, mini and expanded player. Metadata and artwork follow the same item on a track change. Map native controls to the same action semantics and derive availability from the entity, client support, account permissions and runtime state. |
| **Playback intent and current occurrence** | The device Program owns what plays. A screen supplies a playable selection and its explicit context, when applicable. The mini and Now Playing read the same current occurrence, position, transport state and available controls. | Playing a single search result plays that result. Choosing a track in an album or playlist starts there in the ordered collection. Rendering cards in a different section or layout cannot change that intent. The accessory is absent before a controllable session exists, stays available while paused, and opens and closes independently of playback. See the [queue contract](../PLAYBACK_QUEUE_CONTRACT.md#order). |

For Swift, route the followed show's Sync Ref to the existing show detail and
project collection data into the same row anatomy used by Pages. Keep decoding
of legacy browse data at the cache boundary and preserve access to existing
offline copies. The app owns the navigation and player presentation.
`SoundsibleCore` owns the data and playback operations that can be tested on
Linux. `SoundsibleDesign` owns reusable SwiftUI visuals and accessibility.

#### First slice and acceptance

- **Enter and find.** On a paired cold launch with available music, the first
  screen offers an item to play or a session to resume. Leave the tab bar
  clear until there is a controllable playback session. Keep the cached
  collection reachable when the station is unavailable. Use consistent
  artwork and credit in the first collection path and in Home.
- **Open the same entity twice.** Open a followed show from both Home and
  Library. Both entries reach the same episode list online. Back returns to
  each origin. A download-only entry is labelled with its scope, and an
  unreachable feed gives the availability state for that show.
- **Play and return.** Start a song with known artwork. Verify its title,
  artist and cover in the mini and Now Playing, pause and resume, and change
  track while artwork is loading. On dismissal, the source and its scroll
  position are intact and playback continues if it was playing. Also check a
  song with missing artwork and one playable from its existing offline copy.

The [I10 build](https://github.com/Arzuparreta/soundsible/actions/runs/48805156693)
was installed on the iPhone. The walkthrough confirmed Home on launch without
an empty accessory, the same show reached from Home and Library, album art and
transport in both player presentations, return to a scrolled list, and a
placeholder on a search result without artwork. Rapid skips left the current
track and artwork in sync. With cellular and Wi-Fi off, a cold launch opened
the saved Library and played a track already downloaded to the phone. The
player showed the artwork fallback in this disconnected launch.

For subsequent PRs, record the affected flow, the shared behaviour and the
surfaces that implement it. Schema generation and engine tests cover
transport. Runtime tests cover identity, playback intent and state
transitions. The app check exercises the user path, including any visible or
accessible state that the change affects. Verify this first SwiftUI slice on
the physical iPhone with [the device workflow](../ios/DEVELOPMENT.md#the-development-loop).
Use the same acceptance cases on web and Android when changing their
implementations, and exercise the relevant projection on other surfaces that
consume the changed contract.

#### Shared client behaviour

Product rules that must execute on the device have one source and run
locally, including when the station is offline. The web and native
presentations supply runtime facts and render the resulting state and
available actions. Station-owned decisions continue to come from Pages,
Sync and Commands. Clients declare capabilities at the runtime boundary.

The first executable rule is the ordered queue section projection.
`scripts/program_policy.mjs` generates the TypeScript and Swift functions
from one ordered rule list. Browser, desktop and Android's packaged UI run
the TypeScript output. SwiftUI runs the Swift output. iOS declares Autoplay
when the station supports planning. CI checks the generated files. Queue
mutations still live in the current playback runtimes.

Use the same ownership boundary across flows:

| Behaviour | Shared implementation | Surface adapter |
| --- | --- | --- |
| Browse, search and open an entity | The station builds Pages and Sync. A client decision resolves the destination and scope from the Ref and the intent. | The router or navigation stack retains the query, scroll position and Back origin. |
| Show and invoke an action | A client decision combines the declared actions, permissions, capabilities and current state. It produces a station command or a local intent. | The surface places the control and reports progress and the result. |
| Play, queue and continue | A device Program transition takes a state and an intent and yields the next state and effects. The queue projection reads that state. | Web Audio, Media3 and AVFoundation execute media, decoding, timing and system effects. |
| Go offline and return | A client decision selects a saved source or a defined unavailable state using the same Ref and scope. | The surface supplies its cache and copy availability and executes file I/O. |

Converge existing clients at these boundaries when a flow changes. Shared
behaviour runs as product code in each applicable surface. Use shared cases
to verify both that implementation and its adapters. TV and car consume
the decisions relevant to their browse and controls. The queue projection and
the collection action policy generate executable code for Solid and SwiftUI.
The same generator defines the Autoplay runway thresholds, lyrics timing,
music search history rules, collection query matching, the Songs order and
file filter, and passive listening event classification. Client routing,
Program transitions and offline source selection still have separate implementations.

#### iOS listening acceptance

Web, packaged Android and iOS run the same generated listening thresholds and
event classification. The native player measures forward audible position on
each AVPlayer deck, including the overlap during a crossfade. A play has its own
session identity even when both decks hold the same recording. A load failure
keeps the existing tally only when retrying the same occurrence and recording.
A natural end finishes the outgoing occurrence. Replacing a context or
cancelling a fade discards the retired deck's unfinished outcome.

The station advertises `listening_events` to an authenticated account with
library read access. The iOS client pins each best-effort event to the
verified pairing and account. The station checks that account and the
current I28 learning preference before using the existing signal writer.
Events that cannot reach the station are dropped. Occurrences started
before session verification have no verified destination. Old cached rows
can supply track IDs and display credit. A local file selected in place of
a row's recording contributes its own file ID. A catalog description can
supply known recording evidence without assuming a YouTube resolution.

The Swift suite exercises playback clocks and crossfade-like overlapping
occurrences. Station tests verify real persistence, account isolation and
opt-out. Physical iPhone acceptance is pending. With a matching station
build, inspect the account's stored Discovery events while exercising:

- Play a station file past 30 seconds, lock the screen and let it finish.
  Seek forward and pause before the threshold on another play.
- Play two consecutive copies of the same song with crossfade enabled.
  Check the outgoing completion and separate incoming play session ID.
  Try an explicit early Next in the context and after Radio or Autoplay
  takes over. Compare source, event, duration and listened seconds.
- Force incoming preparation to fail, replace the queue during a fade and
  seek straight to the end. Verify the resulting stored outcomes against
  the audible playback.
- Tap a song in active search, then play an episode for 30 seconds.
  Search selection is the existing intent signal. The episode uses the
  existing podcast listen event.
- Disable learning in Settings, play again and confirm the account has no
  new signals. Play a downloaded copy without a network path to the
  station. Reconnect or pair to a separate account and check the new
  session receives no earlier events.

#### iOS queue acceptance

The **Up next** button in Now Playing opens a native sheet. Its sections
project the active Program in order: Requests, the chosen collection and Radio.
Page rows offer the request Actions declared by the station. Playable Sync
rows offer the same local actions, including from the cached Library. Both
paths use the player already attached to the app. Queue edits invalidate a
prepared successor when its occurrence changes.

The Swift suite checks duplicate occurrences, stale edits, lane boundaries,
shuffle, repeat and the shared Program vectors. On the iPhone, verify that:

- Starting with an album or playlist playing, request the same song twice from
  Search or Library. **Play next** goes ahead of those requests. Reorder and
  remove one duplicate. Tap a lower entry to play it and confirm the remaining
  requests keep their order as playback advances.
- Clear Requests and remove a collection with repeat-all on. The sounding
  song stays in place. Start Radio from Now Playing, then stop it while a
  recommendation is playing. Only future Radio songs leave.
- With crossfade enabled, edit the next occurrence while its deck is preparing.
  The new successor plays at the boundary. Close Up next and Now Playing and
  confirm the source retains its position.
- With the phone disconnected, play one saved track and request another
  downloaded track from Library. The queue opens and the second copy plays.

Physical acceptance and screenshots are pending. The development workstation
had no iPhone on USB or access to an iOS Simulator during implementation.

#### iOS collection acceptance

Library, Pages and Now Playing share an account-scoped Sync snapshot. The
station supplies collection identities. The generated policy chooses the
action from membership, favourite state, permissions and surface support.
SwiftUI sends explicit commands and refreshes the snapshot after writes.
Playlist editing uses stable references and checks ordered membership before
committing edits. The editing controls depend on the session's
`playlist_editing` capability.

- Start a catalog preview, favourite it from Now Playing and open Favourites
  in Library. Unfavourite it and verify playback continues and the song stays
  saved. Remove an online-only song from the collection and verify the change
  is visible in the web library.
- Bookmark a catalog artist and album. Open each from Library, then open a
  library album bookmarked on the web and play from its local track order.
- Create a list from the song picker, add two songs, reorder and remove tracks,
  rename the list and delete it. Change a playlist on the web while the iOS
  track editor holds its earlier order and confirm the iOS action reports the
  conflict and preserves the web edit.
- Verify Library and existing offline copies are available while disconnected
  and that read-only accounts can browse without mutation controls.

Physical acceptance and screenshots are pending. The workstation had no
connected iPhone or iOS Simulator.

#### iOS discovery acceptance

Discover uses the search tab before a query is entered. Browse its music
shelves, open Release Radar and follow a result to the same album or artist
Page used by Search. Home's New Releases shelf comes from the listener's
Taste Profile and loads independently of the rest of Home. Both Pages use
the engine services already used by web and Android.

- Start a recommended full track, request another and start Radio from an
  eligible song. Return from the player or an entity Page to the same shelf.
- Enter a query and check that catalog results replace the recommendations.
  Clear the query and confirm that the visit is restored. Refresh Discover
  and check that the existing shelf stays usable while the station rebuilds.
- Mark a song **Not interested**, choose **Less from this artist** on a song,
  and undo each action. Confirm that the station applies feedback to the same
  account in the web feed and never changes collection membership.
- Check a station that lacks `discovery_pages` and a read-only account. The
  former keeps normal Home and Search and the latter can browse recommendations.

Engine tests exercise both feeds and the round trip from a Page card to the
shared ranker and undo. Swift package tests cover the versioned transport.
Physical interaction and screenshots are pending. The development workstation
had no connected iPhone or available iOS Simulator.

#### iOS podcast acceptance

Podcasts has its own native tab on stations that advertise `podcast_directory`.
It shows followed shows, Apple directory search and the popular show and
episode charts. The directory uses the same provider services as web and
Android. The station returns market and category options and identifies a
shelf that failed independently of the rest of the Page. Show actions use
Commands and playback uses the Program and Media channels.

- Search by a followed show's title or host and keep one result when the
  directory returns an alias. Open an unfollowed show, follow it explicitly,
  return to your shows and unfollow it. Check the same subscription in web.
- Select a market and a category, open a popular episode and start playback.
  Retry a failing chart while keeping followed shows usable. Verify a read-only
  account can browse and an older station can still open shows from Home.
- In Settings → Podcasts, select a country and open Podcasts to verify that both
  charts use it and the previous category clears. Change the country from the
  Podcasts tab and reopen Settings. Check persistence after relaunch and compare
  the preference on web. A read-only account can inspect its saved country in
  Settings and browse another storefront for the current visit.
- Play an episode, skip in both directions, switch to another item and reopen
  the episode. Repeat after relaunch and with a downloaded copy of the same
  episode. Complete it and check that selecting it again starts at zero.
  Use the lock screen to verify the skip intervals and switch back to music.

Listening progress belongs to the device, station and account. A new install,
another station or another account starts with its own progress. The shared web and
Swift policy covers checkpoint cadence, position bounds and replay after
completion. Each runtime supplies its own storage and player callbacks.

#### iOS lyrics acceptance

Now Playing opens a native lyrics sheet for songs on stations that advertise
`lyrics_read`. The app requests the same playable Ref used by Media. The
station resolves lyrics using the existing cache and provider selection, and
returns the line timing and saved offset for the rendition when available.
Swift and web use generated functions for timing confidence, highlighting and
seeking. AVFoundation remains the source of playback position on iOS.

- Open Lyrics while a downloaded or streamed library song is playing. Check
  that the highlighted line advances, scroll away and resume following,
  then tap a later line and check the seek position includes the saved offset.
  Close the sheet and confirm the song and Now Playing stay open.
- Switch songs while lyrics are loading. Check that the first response cannot
  replace the second song's lyrics. Verify plain text, instrumental, no
  match and provider failure independently.
- Check an exact file, a catalog preview, a podcast and an older station.
  An unverified rendition can show words with timing disabled. The lyrics
  control is hidden for podcasts and stations without the versioned read.

Open **Adjust timing** on a timed recording and tap the line that is starting.
Leave and reopen Lyrics to verify the shift is stored for that recording.
Reset timing and verify the stored offset clears. A station that serves the
editable field grants it only to an account with library write access. Plain
lyrics and read-only accounts keep their existing reading and seeking controls.
Per-syllable rendering remains a follow-up.

#### iOS Autoplay, downloads and search acceptance

- Start a song, add a request and inspect Up Next. Autoplay uses the station
  default for a fresh selection, with a temporary override in the current
  queue. Requests and collection tracks play first. Turning Autoplay off
  while a plan is loading or after it returns removes future suggestions.
  Repeat, Radio and podcast playback suspend Autoplay.
- Open Settings → Station Downloads and compare the rows with web Downloads.
  Cancel a pending job and retry an interrupted or failed job. Check that the
  station updates both clients. When the read fails, the last snapshot stays
  visible with its actions disabled. Check a read-only account and a station
  without `download_queue`. The Offline section still describes phone storage.
- Submit two music queries, then return to the empty Search field. Reopen an
  entry, remove one and check the clear and disable controls. Launch offline
  and reopen the saved history. Unpairing clears it with the other paired data.
- Filter a downloaded collection, try an unmatched query, and clear the
  filter. Open and dismiss Now Playing and check the filter stays in place.
  Play a repeated occurrence in a filtered playlist and verify the filtered
  result order becomes the playback source.

#### iOS Library and Settings acceptance

- Open Library → Albums or Artists, search, open a result and go back. Check
  that albums with the same title remain distinct, collaborations appear
  under each credited performer, and albums play in disc and track order.
  Update from an older station and verify the new destinations appear when
  Sync supplies their membership. Reopen a downloaded album offline.
- In Settings, choose System, Light and Dark. Check tabs, Now Playing and
  sheets in the chosen scheme. Open the same song with artwork accent on
  and off. Check the fixed accent with unavailable artwork and Increase
  Contrast, then relaunch to verify the preferences persist. Custom theme
  editing remains a follow-up.
- In Discover, compare a Release Radar card with a two-line title with a
  neighbouring one-line card. Their artwork edges should line up while the
  rail shows the full credit, date and reason. Check that artwork aligns in
  the expanded grid and loads as the listener scrolls through the rail.
- Compare Settings on iOS and web while paired to the same account. Change
  the Autoplay default during playback and verify that the active queue
  keeps its setting and a fresh selection takes the new default. Check
  that a failed write retains the last confirmed value.
- In Library → Songs, switch between Recently added, A–Z and Favourites
  first, then enable Downloaded. Search inside the result and play or shuffle
  it. Check the queue against the visible rows and relaunch offline to check
  that sorting and filtering still work. Downloaded refers to files the
  station holds. The offline actions manage copies on the phone.
- In Library → Playlists, move a playlist and save. Web and iOS should see
  the same account order after refreshing. Cancel a second edit and check the
  saved order. Change the order on web while an iOS draft is open, then save
  the draft. The station should reject the stale edit and iOS should refresh
  Sync. Check that editing tracks inside a playlist still works.
- Open Change cover on a playlist from its options menu or the collection
  context menu. Pick a member and check the new cover in the list and detail,
  then refresh the web client. Choose Automatic and check that the first member
  with artwork takes over. Open the picker on an empty playlist and on a
  playlist containing saved previews. Remove a member on web while the iOS
  picker is open and verify the stale choice refreshes before it can be retried.
- In Settings → Recommendations, toggle learning and compare the setting on
  web for the same account. Cancel a reset, then confirm one on a test account.
  Verify the profile clears, the switch keeps its value and Discover and New
  Releases refresh on their next visit. Check that a failed write preserves
  the confirmed setting and that an older station omits the controls.

#### iOS search, episode and playlist acceptance

- Search for a query with songs, artists and albums. Switch between All and
  each category, open a result and go back. Verify the category and query
  still apply. Clear the query and reopen it from recent searches.
- Open a followed podcast with several episodes and one station download.
  Search the loaded episode titles, then filter to station downloads. Verify
  that a copy saved on the iPhone alone does not count towards this filter.
  Search for a title on a later page and load more while the current matches
  are empty. Clear the filters and verify the full loaded list returns.
- Duplicate a playlist from its detail and from a library card. Compare the
  copies on web and iOS, including their names and ordered track membership.
  Repeat with an empty playlist and with a playlist that includes the same
  recording twice. Verify that a read-only account cannot duplicate and that
  an older station omits the native action.

#### iOS album, metadata and downloader acceptance

- Open Library → Albums. Compare the sort choices and genre or year filters
  with the web library. Clear the filter and check that all albums return.
  Reopen from the cached collection while offline. A snapshot from an older
  station should still offer both alphabetical sorts.
- Edit a station song from its row menu, then open it again from Now Playing.
  Verify the four saved fields and cover in the web library. Upload and
  remove a cover, and check that the other renditions of a recording keep
  their metadata. Try a read-only pairing and a station predating the editor.
- Pair an administrator's iPhone using a visible code. Open Settings →
  Downloads, change the quality and each update preference, then confirm the
  station reports the same values on web and after reopening the iOS screen.
  A member account should see the station queue when available and have no
  access to the downloader preferences.

#### iOS search, sharing and pairing acceptance

- Open Discover, switch to YouTube and submit a text query. Confirm the
  results can play, queue and download through the same station. Paste a
  YouTube video link in Music search and check that the result names the exact
  video. Return to Music and verify its categories and recents. Pair with a
  station predating this Search Page mode and verify that Music still works.
- Share a song from a collection row and again from Now Playing. Compare the
  public link with web for the same recording. A local file without a video
  ID and a podcast episode share their title and artist or show as text.
  Repeat with a downloaded song while the station is disconnected.
- Open Settings → Paired Devices. Revoke a test credential and confirm it
  disappears from the list on iOS and web. Switch accounts to verify the list
  is scoped to the signed-in person. Revoke the current QA phone to confirm it
  returns to pairing. Check that a read-only credential keeps playback access
  and that the paired-device controls require the full app pairing.

#### iOS offline, device playback and catalog download acceptance

- Make two overlapping playlists available offline. In Settings → Offline
  downloads, check transfer progress and the finished copies' sizes. Remove a
  copy owned by one collection and verify that a shared copy stays available.
  Exercise cancellation, retry after a failed transfer and relaunch with the
  station disconnected. Another pairing opens its own index and transfer journal.
- From a song menu, choose Play on device and select an online peer. Check that
  the target receives the exact file or catalog recording and that playback on
  the phone continues. Check the message when an online target rejects the command,
  the disabled rows for unavailable targets, and dismissal on a pairing change.
- Request a station download for a catalog recording with ambiguous matches.
  Cancel once and check that no job was added. Open the picker again, choose
  a different upload from the first candidate and check the queue's video ID.
  An expired selection asks the listener to request fresh candidates. An older
  station can still queue unambiguous downloads.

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
| Lagging app against a newer engine | session handshake: the engine serves the current and the previous contract major (Q5) | outside that window the app says which side to update instead of failing screen by screen |
| Design | tokens regenerate; screenshots per platform | web Playwright design spec; iOS screenshots through `scripts/ios_device.sh` |
| Strings | iOS catalogue generated from the shell dictionaries | a missing key fails the generator |
| Product flow | shared [acceptance cases](#first-slice-and-acceptance) and a native implementation on each affected surface | the path loses entity identity, action semantics, playback state or the return position |

A generated **capability matrix** (capabilities × platforms, from each
platform's declaration) is planned to replace hand-kept parity lists, as
`scripts/android_parity_inventory.py` did for Android against the web. It
reports what is available. The acceptance cases verify what a person can do.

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
| E1 | Every route classified: channel, audience, consumers (web, Android, iOS, Auto, interop), fate (keep, move to v1, merge, delete). A test fails for an unclassified route. Every route the Android entry reaches is `public`, contract v0 (Q8). X1 routes deleted. | 244 routes classified; deletion and merge list reviewed with the owner; a CI check built on the reachability of `scripts/android_parity_inventory.py` fails when Android-reachable web code calls a route that is not `public` |
| E2 | `api_contract.py` reads every schema under `shared/contracts/api/`, emits TS and Swift; `--check` in CI | the DJ schema's TS output is byte-identical to today's; the Swift output builds with `swift build` on Linux |
| E3 | `GET` session handshake: engine version, contract majors served, products, capabilities and scopes | Native clients read it at connect. The versioned path supplies the major for a media player that cannot send a header. |
| E4 | Media: one URL per Playable, resolved at open, `Range`, credential = the device's media key (Q6) | an iOS podcast episode listed more than 15 minutes earlier plays; a preview plays from a Radio plan; the key reads only media and artwork, dies with the device, and appears in no log, diagnostic or error report; the pull request includes a security review |
| E5 | Pages schema and `shared/pages/` with `search`, `podcast_show`, `artist`, `album`, `home` | responses validated against the schema in pytest; the car home is expressible as a Page |
| E6 | Ref encoding and stable playlist IDs with a migration | renaming a playlist keeps its Ref. Name routes remain within the Q5 compatibility window. |
| E7 | One Sync document with a cursor | the web and Android read it instead of the six collection reads |
| E8 | Commands schema for what I2–I4 send | validated in pytest |
| E9 | Events schema; `library.changed` carries the revision to pull | Socket.IO payloads validated in tests |
| E10 | Base modules moved into context packages (Q9), one context per pull request | no behaviour change: the moves and import rewrites are the whole diff; `tests/test_layering.py` gains the package rules |

**Phase 2 — iOS on the contract.** I1 (package split), then I2 search, I3
podcasts, I4 Radio as the first slices; I5 conformance vectors; I6 remote
target; I7 strings; I8 tokens and primitives; I9 native surfaces one by one.

**Phase 3 — web alignment.** W1 screen-model/view split starting with Search,
Album, Artist and PodcastShow; W2 those routes draw Pages; W3 primitive
catalog; W4 generated token layer (no visual change: design screenshots
unchanged).

**Phase 4 — Android alignment.** A1 Android Auto from Pages and Sync on
generated Kotlin types, with `/api/car/*` served while v0 is in the Q5 window.
A2 vectors run in the JVM tests. The Q8 transition ends when every
Android-reachable call is v1.

Every implementation item follows the repository rules: its own branch and
pull request, one impact label, all checks green on the latest head.

## Open decisions

| # | Question | Options | Recommendation |
| --- | --- | --- | --- |
| Q1 | The three iOS gaps | (a) build them as the first slices of the new contract; (b) patch `/api/car/*` now (stream tokens in the tree, a radio node, a search screen on car search) and migrate later | **Decided (a)**, see [decisions](#decisions). |
| Q2 | iOS UI technology | (a) SwiftUI, native runtime (today); (b) Capacitor with the web UI and a native runtime, as Android | **Decided (a)**, see [decisions](#decisions). |
| Q3 | How far the engine drives screens | (a) Pages for content screens only; (b) also collection and tool screens | **Decided (a)**, see [decisions](#decisions). |
| Q4 | Schema toolchain | (a) extend the repository's own generator (`scripts/api_contract.py`); (b) OpenAPI 3.1 with third-party generators | **Decided (a)**, see [decisions](#decisions). |
| Q5 | Versioning the public contract | (a) `/api/v1/` prefix plus handshake, additive changes within a major, removals after one release; (b) version header on existing paths | **Decided (a)**, with the compatibility window "current and previous major" instead of "one release", see [decisions](#decisions). |
| Q6 | Media credential for `AVPlayer` and head units | (a) a per-device media token in the URL, revoked with the device; (b) header through a resource loader (today's `StreamAssetLoader.swift`) plus short-lived signed URLs | **Decided (a)**, see [decisions](#decisions). |
| Q7 | Source of strings | (a) the TS shell dictionaries stay the source, exported to an Apple string catalogue; (b) move the source to JSON (ICU) and generate TS | **Decided (a)**, see [decisions](#decisions). |
| Q8 | Android's packaged web bundle lags the engine | (a) a compatibility window for every internal endpoint it calls; (b) load the UI from the station when connected, keep the packaged UI for the phone library and offline start; (c) Android's web bundle uses only v1 for data | **Decided (c)**, with today's Android-reachable routes as contract v0, see [analysis](#q8-analysis-androids-packaged-web-bundle) and [decisions](#decisions). |
| Q9 | Engine regrouped into context packages | (a) yes, by mechanical moves guided by the import graph; (b) keep the flat modules | **Decided (a)**, as E10, see [decisions](#decisions). |
| Q10 | Collection screens on native | (a) computed on the device from Sync; (b) Pages from the engine | **Decided (a)**, together with Q3, see [decisions](#decisions). |
| Q11 | Kotlin generation | (a) generate Kotlin too; (b) Android native keeps hand parsing for its small set | **Decided (b) now, (a) in A1**, see [decisions](#decisions). |
| Q12 | What keeps a product flow consistent across data sources and surfaces? | Use shared entity identity, scope, media and playback rules with native navigation and rendering. | **Decided**, see [product primitives](#native-player-product-primitives). |

## Decisions

| Date | # | Decision | Consequences |
| --- | --- | --- | --- |
| 2026-12-09 | Q1 | The iOS podcast, Radio and search gaps are built directly on the new contract. `/api/car/*` gets no new features. | I2–I4 wait for the contract pieces they use: E2 (Swift output), E3 (handshake), E4 (media), E5 (`search` and `podcast_show` Pages), E8 (the plan command). `/api/car/*` stays as it is for Android Auto until A1. |
| 2026-12-09 | Q2 | The iOS app stays SwiftUI with a native runtime, to use everything the platform offers: performance, Liquid Glass, system integration. | The deployment target is already iOS 26 (`ios/project.yml`), so Liquid Glass and the current SwiftUI APIs need no fallback. `SoundsibleDesign` (I8) uses system materials and controls for chrome (tab bar, mini player, sheets, menus) and the shared tokens for content (type scale, spacing, artwork, accents); the W3 mapping table records, per primitive, where iOS follows the system instead of the web's look. Large lists use lazy SwiftUI containers with artwork decoded off the main thread; their scrolling is measured on the device, not assumed. |
| 2026-12-09 | Q3, Q10 | Three kinds of screen, three sources. **Content** screens (Home, Discover, Search, catalog artist and album, podcast show, Classic composer and work) are engine Pages. **Collection** screens (Songs, Albums, Artists, Playlists, Favourites, one playlist, downloads on the device) are computed on the device from Sync. **Tool** screens (Now Playing, queue, DJ workspace, settings, pairing, metadata editor, device sheet) are native on each platform, built from the behaviour contracts. | E5 composes content only; no Page kind is added for a collection or tool screen. E7 carries every field a collection screen sorts or filters by, because those screens work offline. |
| 2026-12-09 | Q4 | Types are generated by the repository's own `scripts/api_contract.py`, extended to several schema files and to Swift (E2). No OpenAPI generator in the build. | No Java or Node step on the iOS path. If a third party or an agent needs an OpenAPI description, it is exported from the same schemas; it is never the source. |
| 2026-12-09 | Q5 | The public contract lives under `/api/v<major>/`. Within a major only additive changes are allowed: new optional fields, Page kinds, section layouts, commands, capabilities; clients ignore what they do not know. An incompatible change waits for the next major, which groups every incompatible change pending at that moment. **Window: the engine serves the current and the previous major.** A new major is published only when the owner decides it; there is no fixed time between majors. Each app is built for one major and speaks only that one. | The handshake (E3) returns the majors the engine serves. An app whose major the engine no longer serves shows "update the app"; an app built for a major newer than the engine's current one shows "update Soundsible on the server"; inside the window the app hides capabilities the engine does not declare. Compatibility code exists only in the engine: one adapter from the previous major to the current services, tested in pytest; the apps carry none. The release that stops serving a major says so in its release notes and its pull request carries `impact:major`. Routes used only by the web the engine serves itself are not part of the contract and keep changing freely. Agents never start a new major on their own: they make the change additive or propose the major to the owner. |
| 2026-12-09 | Q6 | Each device gets a **media key**, separate from its session credential. It allows only reading the audio bytes and artwork of its account, travels in the media URL as a query parameter, and is revoked with the device. One media URL per Playable, resolved to bytes when opened (E4). | `AVPlayer`, background `URLSession` downloads, CarPlay and Android Auto head units and future cast receivers use plain URLs. Once E4 lands, iOS deletes `StreamAssetLoader.swift` and Android deletes the per-open token minting through `/api/podcasts/enclosure/peek` in `PodcastDataSource.kt`. E4 guarantees the key appears in no engine log, diagnostic or error report, and its pull request includes a security review. Precedent on the same engine: OpenSubsonic clients already send credentials in stream URLs. |
| 2026-12-09 | Q7 | The TypeScript shell dictionaries in `ui_web/src/lib/i18n/shell/` stay the source of strings. A script exports the keys iOS uses to an Apple string catalogue (`.xcstrings`), converting `{name}` placeholders. | No change to the web and no payload change. A key iOS uses that is missing from a dictionary fails the generator (I7). |
| 2026-12-09 | Q8 | Android keeps its web bundle packaged in the APK; the data it asks for goes through the versioned contract, as on iOS. The routes today's APKs reach (111 path literals at `cb316f13`) are **contract v0**; a request without a contract version is v0. | E1 marks those routes `public` and adds the CI check. From then on a v0 route changes only additively; a changed or removed one keeps a wrapper while v0 is in the window. This binds the web as well: until its data layer reads v1, a change to one of those routes is a new field or a new route, never an altered one. When v1 ships, v0 becomes the previous major and stops being served only when v2 ships. APKs released before E3 have no handshake, so when v0 leaves the window they fail without the "update the app" screen; that happens once. |
| 2026-12-09 | Q9 | The base's flat modules move into context packages (identity and access, devices and playback presence, media, acquisition, collection; in `shared/main/`: catalog, listening intelligence, podcasts, Live) as E10. | Move-only pull requests: the file moves and the import rewrites are the whole diff, one context per pull request, after E1, each opened when no other open branch touches the moved files, so parallel work does not meet rename conflicts. |
| 2026-12-09 | Q11 | No Kotlin generation now: Android's native code parses only the Program and the car tree by hand. `api_contract.py` gains Kotlin output as part of A1, when Android Auto starts reading Pages. | A1 depends on E2's generator accepting a third language; the design of E2 keeps the emitters separate so that is an addition, not a rewrite. |
| 2026-12-11 | Q12, I10 | A flow owns its destination, scope and return behaviour. Refs, media presentation and Program semantics carry through its entry points. Pages and Sync supply its data. | This clarifies Q3 and Q10. The first implementation slice is find, play and return on iOS. Validate it as a product flow on the physical phone. |
| 2026-12-11 | Q13, I11 | Keep SwiftUI and share executable product rules across clients. Generate the ordered queue sections from one source as the first application. | Clients adapt facts, capabilities and effects to their platform. Shared behaviour applies across product flows. |
| 2026-12-11 | I11 | The native queue sheet projects the local Program. Request actions reuse Page and Sync playback inputs, and row edits use occurrence IDs. SwiftUI owns presentation and the audio adapter reconciles the staged successor. | The shared queue contract and labels apply to iOS without a station queue or a separate view-owned play order. |
| 2026-12-11 | I12 | The app projects collection actions from one account-scoped Sync snapshot. Station Pages supply collection keys for catalog aliases. Playlist edits name the list by Ref and carry the ordered membership the editor opened with. | Both clients use the same action rules, playlist persistence and collection events. The iOS editor detects concurrent membership edits and keeps playback independent of library changes. |
| 2026-12-11 | I13 | Serve Discover and New Releases as separate Pages over the existing recommendation services. Keep feedback targets separate from playback and collection identity. | Native discovery uses the same station ranking, cache and feedback operations as the v0 clients. New Releases can load without delaying Home. |
| 2026-12-11 | I14 | Give podcasts a dedicated content Page and tab. Resolve popular episodes when opened, and keep progress on the listening device. | v0 and v1 share directory services and the station's market preference. SwiftUI uses the same show Refs and local Program for followed, search and chart entries. |
| 2026-12-11 | I15 | Read lyrics through a typed station endpoint keyed by the playable Ref. | A separate handshake capability distinguishes stations with the new route. Device timing uses the same rules as web. |
| 2026-12-12 | I26 | Apply the same song ordering and station file filter in web and Swift, with collation supplied by the device locale. | Ties keep recency order. SwiftUI uses the same visible rows for search results, playback and shuffle. |
| 2026-12-12 | I27 | Send the playlist order the iOS editor opened with and save through the same operation as the web route. | Sync supplies the account order and a stale draft cannot overwrite a concurrent edit. |
| 2026-12-12 | I28 | Expose the account's learning preference and profile reset through the versioned session read and Commands. | Web and iOS use the same account operations. A confirmed write refreshes native Discover and New Releases. |
| 2026-12-12 | I29 | Send playlist artwork through the existing playlist edit and resolve the displayed cover using the same generated selection policy on web and iOS. | A choice identifies a playlist member, the edit carries the observed membership and saved-preview artwork uses the station Media channel. |
| 2026-12-12 | I30 | Read available storefronts and the account country through Session. Both SwiftUI entry points use the existing country command. | Settings can load independently of the charts. A confirmed write invalidates the directory request so the active market and category refresh together. |
| 2026-12-12 | I31 | Read one ranked Search Page and apply the generated category policy on the device. | Switching categories preserves the query and ranking and makes no additional station request. |
| 2026-12-12 | I32 | Filter loaded episode titles with the shared collection search policy. Match downloaded episodes against the station files in Sync. | Pagination remains available while a filter is active. The playback context follows the visible episode order. |
| 2026-12-12 | I33 | Duplicate station playlists with one Command that creates a name and copies the current membership in a single write. | Web and iOS pass localized name suffixes. The station resolves collisions and preserves ordered occurrences. |
| 2026-12-12 | I34 | Add album browse metadata and station ranks to Sync. Generate the filter and collation rules from the same source for Swift and TypeScript. | The native collection uses the saved snapshot offline. Web keeps its existing query against the same station catalog. |
| 2026-12-12 | I35 | Address metadata and cover writes by exact file Ref and reuse the station's track-label operations. | A confirmed edit refreshes the account's collection and artwork without modifying the audio rendition. |
| 2026-12-12 | I36 | Give the native downloader screen a typed settings exchange over the existing station configuration. An administrator's visible iOS pairing receives the narrower `download:configure` permission. | Both clients update the same quality and update settings. The paired permission does not include other instance controls. |
| 2026-12-13 | I37 | Expose YouTube text search and exact video lookup as modes of the same Search Page. | The provider queries and exact lookup cache are shared with web. SwiftUI uses the same link recognition rules and existing playback actions. |
| 2026-12-13 | I38 | Form the public song capsule and the plain-text fallback with shared Swift and TypeScript rules. | SwiftUI supplies the system share sheet. A capsule names the exact video and carries public song metadata. |
| 2026-12-13 | I39 | Let a full app pairing manage revocable credentials for its own account through Session and Commands. | Web and iOS share the station list and revocation operations. The native app uses the current-device marker to exit a revoked pairing. |
| 2026-12-13 | I40 | Give iOS a local copy manager over its existing background session. Keep the offline index and transfer journal scoped to the saved pairing. | A ready file can serve several collections. Releasing one collection leaves copies held by another available. A retry takes a fresh task ID for the same recording and collection owners. |
| 2026-12-13 | I41 | Use the existing device playback contract for the one-shot Play on device action. | The receiving player resolves the track descriptor and confirms the result. The phone retains its own Program. |
| 2026-12-13 | I42 | Return version choices from the existing catalog acquisition service and confirm the selected candidate through a Command. | The station binds each choice to the account, catalog Ref and expiry. SwiftUI presents the shared version-picker label and the station's candidate metadata. |
| 2026-12-13 | I43 | Generate passive listening classification for web and iOS. Use a typed authenticated input to the existing account signal service. | Measure AVPlayer playback by occurrence and bind each submitted signal to the verified session account. Preserve the existing search intent signal and offline best-effort delivery. |
| 2026-12-12 | I21, I22 | Include ordered album and artist membership in Sync from the same catalog used by web. | iOS projects native, offline collection screens. Each item in the detail retains the exact file Ref and station order. |
| 2026-12-12 | I23, I24 | Generate the built-in scheme mapping and artwork accent rules for Swift and web. | iOS stores the choices on the device. Native system appearance, contrast and the shared palette supply the default and fallbacks. |
| 2026-12-12 | I25 | Store the default Autoplay with the account, and keep the active Program's choice on the device. | Native Settings is gated by `autoplay_settings`. The command and web Settings share preference persistence and cache effects. |
| 2026-12-09 | X1 | `/api/discover/feed`, `/api/discover/warm` and `tests/test_discover_feed_route.py` are deleted. | Done in E1's pull request; the expansion functions the Discover feed uses stay. |
| 2026-12-19 | I46 | No CarPlay app. The owner will not pay for the Apple Developer Program, and the `carplay-audio` entitlement exists only there. Car use goes through Now Playing, the remote commands and Siri. | Siri is built on App Shortcuts, which a free Apple ID can sign and classic Siri runs on any iPhone. The iOS 27 audio schemas and MediaIntents need Apple Intelligence hardware and are not adopted until a device can verify them. |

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

**Decision (2026-12-09).** (c), done in this order:

1. E1 marks every route the Android entry reaches as `public`: contract v0
   (all 111 path literals today).
2. E3 ships the handshake; the APK sends the contract major it was built for
   and the engine answers which majors it serves.
3. Until those routes have v1 replacements, they follow the Q5 window: a
   change is additive, and a changed or removed route keeps a wrapper while v0
   is the current or the previous major.
4. A CI check, built on the reachability of `android_parity_inventory.py`,
   fails when Android-reachable web code calls a route that is not `public`.
   When every reachable call is v1, the transition ends.

The window and what an app does against an older or newer engine are recorded
under Q5 in [decisions](#decisions).

## Implementation

Started 2026-12-09 on the branch `platform/contract-rework`. The owner asked
for the whole rework in **one pull request**, built and committed slice by
slice, tested, and reviewed by two independent agents before it opens. Each
slice below is one or more commits; the status table above says which are
done. Decisions taken while implementing are recorded under
[implementation decisions](#implementation-decisions).

### Slice order

The order follows the dependencies, not the item numbers.

| Step | Items | Why here |
| --- | --- | --- |
| 1 | E1 | Every later slice adds routes; the route catalog and its test exist first, so each new route is declared as it is written. X1 is deleted here. |
| 2 | E2 | Every later schema needs the multi-file generator and the Swift emitter. |
| 3 | E6 | Pages, Media, Sync and Commands all speak in Refs; playlists need an id before any Ref names one. |
| 4 | E3 | The handshake and the capability vocabulary that every client reads at connect. |
| 5 | E4 | Media URLs appear inside Pages and Sync, so the channel and the media key come before them. |
| 6 | E5 | Pages: schema, the base page model, Soundsible's page builders. The catalog profile code moves out of `routes/catalog.py` into a service first, because pages may not import routes. |
| 7 | E8 | Commands: the verbs a Page's actions name, executed on Refs. |
| 8 | E7 | Sync: one collection document; the web library store reads it. |
| 9 | E9 | Events: the catalog and the revision on `library_updated`. |
| 10 | W4, W3 | Tokens from JSON (the CSS base layer is generated, no visual change) and the primitive catalog, before iOS draws anything. |
| 11 | I1–I9, I5/A2 vectors | The iOS packages, its first slices (search, podcasts, Radio), the conformance vectors in all three runtimes, the remote target, strings, tokens, the native-surface backlog. |
| 12 | W1, W2 | The web's Search, Album, Artist and PodcastShow split into screen model and view, drawing Pages. |
| 13 | A1 | Android Auto on Pages and Sync with generated Kotlin types. `/api/car/*` remains callable by v0 clients. |
| 14 | E10 | The context packages, last, as move-only commits, so no earlier slice is reviewed through a rename. |
| 15 | — | Full local verification, two review agents, then the pull request. |

### Implementation decisions

| Date | Item | Decision | Why |
| --- | --- | --- | --- |
| 2026-12-09 | all | One pull request with one or more commits per item, instead of one pull request per item. E10's "one context per pull request" becomes one context per move-only commit. | The owner asked for the whole rework in one pull request. Commits keep each item reviewable on its own. |
| 2026-12-09 | E1 | The catalog is one JSON file, `shared/contracts/routes.json`, one route per line, rather than a decorator on each view. Channel, audience and fate are written by hand; consumers are measured by `scripts/route_catalog.py` and checked. | Consumers and fate are facts about clients, not about the view function; one file is what an agent or a check reads without importing Flask. Measuring consumers means the "Android-reachable routes are public" rule cannot drift from the code. |
| 2026-12-09 | E1 | A client is a route's consumer when its shipped code names the route, through any reachable file, comment included. So the TV and Classic bundles count as consumers of most of `lib/api.ts`. | That is the compatibility question: code that ships can call the route. The over-approximation errs towards `public`. |
| 2026-12-09 | E2 | The generator became a package, `scripts/contract/` (one module for the schema and validator, one per language), with `scripts/api_contract.py` as the command line. Definitions are named `<namespace>.<Definition>` and unique across files. | The handoff asked for separate emitters so Kotlin (A1) is an addition. Unique names because Swift and Kotlin put every definition in one module. |
| 2026-12-09 | E2 | Generated Swift enums are open: an unknown value decodes as `.unknown(String)`. | Q5 lets a major add enum values; a closed Swift enum would turn every such addition into a decoding failure in released apps. |
| 2026-12-09 | E2 | Which route answers which definition moved from a map in `tests/conftest.py` to a `response` field in the route catalog; a list means any of them. `dj-place` lists its singular and plural shapes, which the old map chose by reading the request. | One place declares a route; the slightly looser check for `dj-place` still holds its answer to a documented shape. |
| 2026-12-09 | E4 | Media keys live in their own `media_keys` table keyed by hash and tied to the credential row that minted it (one per credential, replaced on re-mint), not as `auth_tokens` rows. | Validity is a join on the live credential, so every way a device dies (revoke, expiry, account disabled or deleted) kills its key with no extra code; and the general bearer path can never mistake a media key for a credential. |
| 2026-12-09 | E4 | The engine writes media paths without any key; the client appends its own. | Pages and Sync answers are cached and logged by clients; a credential inside them would travel everywhere they do. The web needs no key (its cookie works). |
| 2026-12-09 | E4 | `item` audio resolves at open: the downloaded file, else the saved song's preview through its `yt:` collection key. New base kind `catalog_track` (a recording outside the collection: a Radio preview); its id packs the preview's video id. `episode` ids are the signed enclosure URL; remote pictures get a signed `image` path. | "Resolved when opened" is what lets one URL survive a download, and the signature is what lets an engine-minted URL never expire without letting a client choose what the engine fetches. |
| 2026-12-09 | E4 | Ref ids may be 2048 characters (was 512). | A signed enclosure URL with tracking redirects does not fit 512. |
| 2026-12-09 | E4 | Media routes need only an identity (no scope decorator), like `/api/static/stream` today. | The same rule as the v0 routes they replace; a narrower rule would make a v1 client weaker than a v0 one. |
| 2026-12-09 | E3 | The handshake is `GET /api/session`, outside every major and reachable without sign-in; the client's major travels in `X-Soundsible-Contract` on every request. The engine's current major is 1 from this pull request on, so it serves 0 and 1. | An app must learn it is too old before it can sign in, and v1 routes ship in this same pull request. |
| 2026-12-09 | E3 | A route other than the handshake refuses a major outside the window with `400 contract_unsupported` and the verdict. | An app that skipped the handshake still gets an answer it can act on instead of a 404 from a route that no longer exists. |
| 2026-12-09 | E3 | Capabilities are declared per component (`ComponentSpec.capabilities`) and filtered by scope: `remote` needs `playback:control`, `downloads` needs `download:add`, the rest `library:read`. No configuration switch removes one today; the vocabulary is the `session.Capability` enum, held equal to the declarations by a test. | The products are what offer features; a scope is what an account may do with them. Edit actions are gated per card by Actions (E5), not by a capability. |
| 2026-12-09 | E3 | A single passwordless account reached without a credential and off the trusted network is reported with `library:read` only. | That is exactly what it can do: the identity gate lets it through to the routes without a scope decorator, and those read. |
| 2026-12-09 | E6 | Playlist ids live in `settings["playlist_ids"]` (name → id), not in a `playlists.id` column. | The `playlists` table is a projection `replace_library` rebuilds from the headers; the headers are what exports, deltas, fingerprints and every client carry. `playlist_order` and `playlist_covers` already live there keyed by name and move with a rename, so the id rides the same paths with no change to the header encoding of stored libraries. A column would have needed a seventh header field, a new fingerprint layout and a header change in every client. |
| 2026-12-09 | E6 | The invariant (every playlist has one id, never reused, a valid Ref id) is held in three places: the playlist mutators, `replace_library` (whole-library writes from clients that know nothing of ids) and `_assign_playlist_ids` at schema time, which stores ids once for a library saved before them and bumps its revision. | A Ref handed out must not change between reads, so ids are stored, never derived on load. |
| 2026-12-09 | E6 | A Ref id is URL-unreserved characters only; anything else (a podcast GUID, a catalog entity known by provider id and name) is packed by `refs.opaque`: deterministic, reversible by the adapter that minted it, with a leading layout version and no provider name inside. Catalog Refs are minted where Pages build catalog cards (E5). | A Ref goes into a path unescaped, and the provider rule holds even for someone who decodes one. |
| 2026-12-09 | E6 | Products declare their Ref kinds with `refs.register_kinds` when their component registers; Classic adds `composer`, `work`, `recording`, `performer`. | The base never imports a product; a kind belongs to one owner. |
| 2026-12-09 | E5 | Section titles and notes are Messages (`{catalogue, key, params}`) naming keys that already exist in the web's dictionaries (`artist.topTracks`, `album.moreBy`, `search.tabSongs`…), not English text. | The engine has no locale and no dictionaries; the web already titles these sections by key, so iOS (I7) exports the same keys and the web bundle grows by nothing. |
| 2026-12-09 | E5 | The schema's section definition is `PageSection`, not `Section`; a test keeps every generated Swift type clear of SwiftUI and Foundation names. | `Section` would be ambiguous in every SwiftUI file that imports `SoundsibleContract`. |
| 2026-12-09 | E5 | Card and header carry a `date` (YYYY, YYYY-MM or YYYY-MM-DD) for the client to format; the handoff's card shape had none. | Releases and episodes need one, and a date written into `subtitle` would be in no one's locale. |
| 2026-12-09 | E5 | A catalog song's Ref is a `catalog_track` that describes the recording (layout 2: title, artist, duration, identifiers) when the row has no preview id; the media path matches it to audio when opened, by the same `catalog_resolution` as `/api/catalog/resolve`, and plays nothing when the match may be another version. | A search lists dozens of songs; resolving each to a preview while composing the page would cost a YouTube search per row. |
| 2026-12-09 | E5 | Home holds the songs added last, the playlists and the followed shows. The car home's other entries (all songs, favourites, playlists' contents) are collection screens a client draws from Sync. | Q3: Pages compose content only. The car home's playlists and shows are on the page (a test compares them with `/api/car/items/*`), which is what A1 needs. |
| 2026-12-09 | E5 | Pages answer `private, no-cache` and need `library:read`. | They carry the account's own references (what it holds and follows). |
| 2026-12-09 | E8 | One route, `POST /api/v1/commands/<verb>`, with the Ref in the body, instead of a route per verb and kind. The verb list is closed; each product registers a handler per verb and Ref kind, and a verb on a kind nobody registered is `422 command_not_applicable`. | A Page's Actions are verbs on the card's Ref; one route keeps the client a single "send this Action" path and keeps the kinds a product's business. |
| 2026-12-09 | E8 | Idempotency receipts are kept in the instance database for 24 hours per account; a replay returns the stored status and body; a 5xx is not kept; an attempt unsettled for ten minutes is given up. | A phone retries over bad networks; the first answer must be the only effect. A server failure has to stay retryable, and an engine that stopped mid-command must not block the key for a day. |
| 2026-12-09 | E8 | A handler takes everything from the Ref and the engine's own records, never from the body: a `catalog_track` preview id now also packs title, artist and duration (layout 1 gained the fields), an `episode` id signs its feed URL beside the enclosure. | Saving or downloading a catalog song needs its name; a description sent next to the Ref would let a client save one song under another's identity, and an episode download needs its show and GUID from the feed the engine listed. |
| 2026-12-09 | E8 | The v0 mutation routes became thin over new services: `saved_songs` (save, favourite, resolve), `playlists.add_to_playlist`, `catalog_acquisition` (the former `/api/catalog/save` body and the album download), `podcast_subscriptions` (subscribe, unsubscribe) and `download_pump.enqueue`. | The rule for handlers is "call services, never routes"; moving the bodies out is what lets v0 and v1 run the same code. |
| 2026-12-09 | E8 | `download` needs `download:add` for every kind, an album included (the v0 album route asks for `library:write`). | One verb, one scope: a token that may queue downloads may queue an album's. |
| 2026-12-09 | E8 | The `plan` handler gets the planner from product registration (`shared/main/__init__.py` wraps `routes.auto_mode._build_music_plan`). Open smell: `music_plan.build_music_plan` still needs the discovery feed body and the seed graph lookup, which live in `routes/discovery_feed.py` and `routes/discovery_graph.py`; moving them into services is E10 work. | Registration is the one place allowed to reach into routes; the handler itself stays clean. |
| 2026-12-09 | E8 | `plan` takes `item` and `catalog_track`. Each item of the answer carries a `playable` (the collection item, the preview or the described recording), added to `dj.ListeningPlanItem` as an optional field. Excluded Refs become the planner's identities: an item's files, video and recording identifiers. | A native client should play what the plan returns without interpreting `track_id`, `youtube_id` and `external_ids`. |
| 2026-12-09 | E8 | The artist card no longer offers `start_radio`, and `pages.Action` lost `remove_download` and `not_interested`; `keep_offline` is a device action. | No engine path backs them: the web's Radio seeds from a song only. A test now holds every Action to the device or to a command registered for the card's kind; adding them back later is an additive change. |
| 2026-12-09 | E8 | Bookmarks saved by command carry the destination the web would have written (`/artist/<name>?view=discover&deezer_id=…`) and no cover. | The saved-entities store keys bookmarks by the destination's ids; the web fills a missing cover when it opens the bookmarked page (`fillEntityCover`). |
| 2026-12-09 | E8 | Found while writing the handlers: the media channel looked an `item` up as a track id, so an item whose file was replaced (`id_replacements` keeps the item id and gives the file a new one) streamed its preview or a 404. `user_cores.get_item_track` resolves through `collection_files` first; media and commands use it. | Real defect from E4, fixed with a test. |
| 2026-12-09 | E7 | The Sync document is the whole collection every time it changed, not deltas: the cursor answers 304 when nothing changed, and the answer is gzipped. | The web's canonical path already installs full collection snapshots; measured on 3,000 songs the document is 5.6 MB raw and 0.36 MB gzipped (17 ms at level 6). Deltas can be added inside the major as an opt-in. The engine compressed no JSON before; v0 answers are left as they were. |
| 2026-12-09 | E7 | The document keeps the snapshot's lists the web installs (`items`, `files`, `saved`, `settings`) and adds Refs: on each item, on playlists (now a list of `{ref, name, items}`), on followed shows and on bookmarks, which ride in the same document. | One schema serves the web store without a rewrite and gives a native client Refs for everything it opens or plays. Bookmarks change the cursor through their file's stamp. |
| 2026-12-09 | E7 | An item whose id cannot be a Ref (an id from an old portable import) gets `ref: null`; a bookmark of a library album or artist opens `album:<id>` / `artist:<id>`. | Item ids are file hashes or UUIDs, but imports kept whatever id the export carried. |
| 2026-12-09 | E7 | The web reads the handshake from E7 on (planned for W2): once per account, kept as a settled boolean so only the first sync waits. With no handshake, or one without major 1, it keeps the v0 reads; `X-Soundsible-Contract` goes only on the handshake and `/api/v1/` requests. | The Android app's copy of the bundle can be newer than its station; an older engine has no handshake, and may not list the header for a cross-origin request. Browser specs without a handshake keep exercising v0. |
| 2026-12-09 | E7 | `GET /api/v1/sync` needs `library:read`, unlike `/api/library/collection`, which needs only an identity. | The same rule as Pages; a scoped token that may only control playback has no business reading the collection. |
| 2026-12-09 | E9 | The catalog is three definitions of the events schema, `ServerEvents`, `ClientEvents` and `EventAcks`, each property an event name and its payload, rather than a separate catalog file like `routes.json`. | The generators then emit the catalog itself: the web types its socket from `ServerEvents[...]` and a type check fails for an event the catalog lacks. Who an event is sent to is written in each entry's description; it is a fact about the emit site, and the rooms are few. |
| 2026-12-09 | E9 | `library_updated` (and `favourites_updated`, `saved_entities_updated`) carry `cursor`, the sync cursor after the change, not a field named `revision`. | "The revision to pull" of the plan is what the client compares with what it holds: the Sync document's `cursor`. Its `revision` field is the collection's integer revision, which misses bookmarks and annotations; reusing the name would have meant two different things. All three events carry it because all three change the Sync document. |
| 2026-12-09 | E9 | `shared/realtime.emit_to_user` adds the cursor to every collection event; `sync.cursor` lost its `refresh_if_stale` (the v0 collection route still calls it). | Over thirty emit sites, several through the route `api` dict; adding it at the one place they all pass through means a new site cannot forget it. The cursor only reads the database: the document does not depend on the loaded metadata, and a refresh takes the library lock, which an emitter may hold. A nested database block reuses the emitter's own connection, so there is nothing to wait on. |
| 2026-12-09 | E9 | Payloads are validated where they leave the engine, on `shared.presence.realtime.socketio.emit` and `.call`, for every test; a mismatch fails the test at teardown. A static scan holds every literal event name to the catalog, both ways. | Emit sites swallow transport errors on purpose, so a raise inside them would be lost. The scan finds an event that no test happens to emit. It found one stale test fake (a device row with four of its nine fields). |
| 2026-12-09 | E9 | The remote-control payloads are typed at the envelope; the playing track, `live` and `session` stay open objects that point to the remote contract. The web keeps its narrower hand-written views of `Device` and `DeviceState`. | Those shapes are what each device's player publishes and the remote contract owns them; closing them here would turn every player change into an events-schema change. The collection, download and discovery events now use the generated types. |
| 2026-12-09 | E9 | `discovery_feed_ready.reason` is a string a client ignores when unknown, not an enum. | Web tests already send an unknown reason to check it is ignored; an enum would have made forward-compatible reasons a type error. |
| 2026-12-09 | E9 | The Android bundle's `EnginePlugin` forwards `cursor` and `cover_changed` with the collection events, and `AndroidStart` now drops cached covers on `cover_changed` like the web. | It forwarded no payload for those events, so a cover edited on another device kept its old art on Android until restart: a gap, now closed. |
| 2026-12-09 | E1 | 174 of 402 method-routes are `public` (v0), 73 `web`, 155 `interop` (`/rest` and agents). The handoff counted 111 path *literals*; one literal with an interpolated segment reaches several rules and every method of each. | Measured, not estimated. |
| 2026-12-09 | W4 | `shared/contracts/design/tokens.json` holds the 100 cross-platform base tokens (colours across the 4 theme modes, typography, spacing, radii, strokes, density across the 3 interface sizes, motion durations and easings). `ui_web/src/styles/tokens.css` keeps only web-only rules (stage materials, glass, sidebar, shadows, z-layers, desktop breakpoint tightening, `calc()`/`clamp()` recipes, `forced-colors`). | Gives native platforms every visual token without shipping CSS stage/sidebar mechanics they replace with native materials; cascade verification across all 48 theme × contrast × size × viewport × motion states has 0 differences against `HEAD`. |
| 2026-12-09 | W4 | Motion durations in `tokens.json` use integer milliseconds (`--motion-live-pulse-duration` normalised from `1.2s` to `1200ms`). | One unit (`ms`) across JSON and generated targets; `1200ms` is identical to `1.2s` in CSS. |
| 2026-12-09 | W4 | `shared/contracts/design/accent_vectors.json` pins 14 sRGB `artworkAccent` / `accentRamp` cases across dark/light themes, default/custom canvases and extreme seeds, verified in `ui_web/src/lib/artworkPalette.test.ts`. | Locks the contrast-envelope ramp derivation before Swift implements it in I8. |
| 2026-12-09 | W3 | The SwiftUI catalog keeps `SoundsibleDesign` primitives at content level (`PageView`, `SectionView`, `MediaRow`, `MediaCard`, `Rail`, `EntityHero`, `ActionBar`/`ActionButton`/`IconAction`/`BookmarkButton`, `Chip`/`ChipGroup`, `HoldingButton`, `ProgressRing`, `ArtworkView`, `StatusTag`, `NoticeBanner`) while mapping chrome and overlays (`TabView` + `.tabViewBottomAccessory`, `NavigationStack`, `.searchable`, `.contextMenu`, `.swipeActions`, `.sheet`, `.confirmationDialog`, `ContentUnavailableView`) to native iOS 26 controls; `SectionView` avoids `SwiftUI.Section`. | Follows Q2 (native Liquid Glass chrome with shared tokens and content anatomy) without re-implementing web CSS overlays in SwiftUI. |
| 2026-12-09 | W3 | Every `pages.SectionLayout` (with unknown layouts falling back to `rows`) and all 16 `pages.Action` verbs are mapped once in `DESIGN_SYSTEM.md` across primary taps, `ActionBar`, `HoldingButton`, overflow/context menus, swipe actions, capability gates and device vs `POST /api/v1/commands/<verb>`. | Gives I1–I9 and W2 one concrete rendering contract before building `SoundsibleDesign` or migrating web routes. |
| 2026-12-10 | I1 | Keep `ios/SoundsibleKit` as the package directory and name its three products for their roles. Read the handshake on connect and retry; keep the cached collection reachable if the station is offline or needs an update. | Existing SwiftPM CI and XcodeGen package paths still apply. The app can show a compatibility verdict without making offline playback depend on a network call. |
| 2026-12-10 | I2, I7 | Look up a Page Message by its catalogue and key. Export those product keys alongside the shared shell keys in the Apple string catalogue. Obtain the media key only for playback, coalescing concurrent requests for the paired station. | Search results, entity Pages and playback use the same engine composition and references. The string check covers all four web locales and checks placeholders across them. |
| 2026-12-10 | I3 | Put Home and Search on their own native tabs alongside Library. Followed shows come from Home; podcast episode pagination and controls belong to the show Page. Put the mini player in the system tab accessory. | The existing library remains reachable offline. The show controls use the station's declared actions, scopes and capabilities. |
| 2026-12-10 | I4 | Identify queue entries and deck transitions by occurrence, with the three lanes used by the web and Android. Refill Radio with engine-provided recommendations and exclude recently queued Refs. | Repeating one recording as two requests stays possible. Removing upcoming recommendations leaves the sounding occurrence and explicit requests in place. |
| 2026-12-10 | I5, A2 | Put the shared queue cases in `shared/contracts/program/queue-vectors.json`. Read the same cases in Swift, Vitest and JUnit and assert the resulting occurrence order. | Fixtures cover shared playback semantics on the three runtimes without requiring audio or provider responses. |
| 2026-12-10 | I6 | Keep Socket.IO in the app target so Linux Core tests have no Apple SDK or socket dependency. Register only commands the native player can apply and publish with the sequence of the registered instance. | The target can report a revision for an applied transport command. Session import, DJ and system volume remain outside the iOS registration. |
| 2026-12-10 | E7, I1 | Read iOS collections from a persisted Sync document. Retain the old browse cache only as an offline migration source and normalize playback through Media. | Previously downloaded files remain reachable during upgrade. A playlist opened from Home uses its stable Ref. The custom AVAsset resource loader is retired. |
| 2026-12-10 | I8 | Emit theme palettes, density and shared metrics into the Swift design module. System text size selects density and SwiftUI owns system chrome. Quantized sRGB ramp derivation uses the same vectors as web. | The platform uses the shared accent contrast envelope while artwork decoding and sampling stay with the native loader. |
| 2026-12-10 | W1 | Introduce a non-JSX screen model beside each of the four routes. Return live accessors, resources and intents. Keep menu presentation and DOM references owned by the view, exposing attachment through an intent where an existing model effect needs the search field. | Existing components retain their controls and reactive owner. The next slice can change the models' data sources without replacing their markup. |
| 2026-12-10 | W2 | Put the metadata the existing web components use for attribution, local copy matching and catalog actions on their Page or Card. Named reads resolve existing links that carry a name or feed URL instead of a Ref. Share the followed-feed cache between Pages and the previous routes. | The server owns section composition. Browser and Android keep search, release selection, album reconciliation, episode pagination and the immediate cached view of a followed show. |
| 2026-12-10 | A1 | Generate Kotlin readers for Session, Pages and Sync with the existing Android JSON dependency. Android Auto uses Pages for Home, Sync for account-owned browse and voice search, and the station Media URL for online playback. | The previous browse limits, selection validation and local-copy path still apply. The v0 route names remain callable within Q5's compatibility window. |
| 2026-12-10 | E10 | Move the base into `identity`, `presence`, `media`, `acquisition` and `collection`. Group the product services in `catalog`, `listening`, `podcasts`, `live` and `collection`. Discovery feed and seed expansion live in `listening`, where both contract majors use them for planning. | The layering tests check imports into each context. Keep the historical runtime benchmark at the revision documented in its module header, where it can splice the old library implementation. |
| 2026-12-10 | E3–E7, W2 | The identity gate's sole passwordless account gets the same library-read access in the handshake, Pages and Sync. Persist collection Refs independently of imported IDs and serve file-specific rows through `file` Refs. | Remote passwordless stations can still browse. Playlists preserve imported IDs and an exact file selection plays the same file online and offline. |
| 2026-12-10 | E4, E8 | Keep known recording ambiguity in the opaque Ref and pass it to Media and acquisition. Retain all aliases of the accepted exclusion Refs in Radio plans. | An expired provider memo cannot pick a different recording. Large acquired playlists do not crowd recent generated tracks out of the exclusion set. |
| 2026-12-10 | E7, I1, I3, I6 | Scope persisted iOS snapshots to the pairing, migrate escaped playlist pin names and serialize transport publications. Time-sensitive playback work belongs to its queue occurrence. | The phone can reopen its own collection offline, cancel a pending stream, and acknowledge a command with the revision the station accepted. |
| 2026-12-10 | A1, Q8 | Use stable Media paths for podcast episodes listed in Pages. The v0 path remains the compatibility reader for older stations and legacy entry points. | The Android app keeps its packaged player. Migration of the remaining v0 tools and transport routes follows the Q8 sequence. |
| 2026-12-11 | E1, A1, W2 | Mark the three car reads, the catalog artist profile and both podcast episode listings as replaced. Keep them served under Q5. | The catalog records Pages and Sync as their successors. TV still reads the v0 catalog search and album profile directly. |
| 2026-12-11 | E2, I6 | Generate Swift event payloads for device commands and playback registration. Generate the full DJ contract for TypeScript and the listening-plan types used by Radio for Swift. | The engine still validates DJ examples and the complete event catalog against their schemas. |

## Mobile follow-up

| Item | Status |
| I45 | iOS rework: the app built from the shared design system, the web's navigation, one Now Playing surface with DJ as a player mode, and a layered app target | Implemented on `feat/ios-rework`. The [rework handoff](../ios/REWORK_HANDOFF.md) records the plan R0–R12, the checks and the iPhone walkthrough. |
| --- | --- |
| Android station podcast actions | Episode downloads and unfollow use Commands when a Page supplies the applicable Ref. Older station and previously cached rows without Refs keep their v0 call. Following a directory result still carries its metadata through the v0 subscription route. |
| Android Q8 transition | Remaining packaged-bundle calls still span v0 tools, playback and transport. Keep the compatibility routes until those capabilities have v1 replacements. |
| iOS background offline copies | Schedule every missing track before suspension, persist task memberships without credentials and finish through the existing offline index. Unpin, clear and unpair invalidate pending copies. Device acceptance includes locking the phone during a transfer and using the downloaded file afterward. |
| iOS device acceptance | PR #622 installed and launched on the physical iPhone. Searching for an artist returned song, album and artist results with artwork. The [follow-up walkthrough](#evidence-from-the-iphone) records Library, show navigation and playback presentation findings. |

## Follow-up from the platform PR review

- W2 adapts Pages to the existing web screen models. The browser and the
  packaged Android bundle need the v0 fallback while older stations are
  supported. Decide whether the web will render Pages directly or keep a
  typed projection into its view models before extending the catalog and
  episode metadata. Move TV search and album reads to Pages before marking
  their v0 routes as replaced.
- Product hooks are registered at module scope. Verify registry isolation
  when exercising more than one product composition in the same process.
- Merge the platform PR with a merge commit to preserve the implementation
  slices for bisecting and selective reverts.

## Findings outside the plan

- **X1.** `/api/discover/feed` and `/api/discover/warm`
  (`shared/main/routes/discovery_graph.py`) have no client in the web, Android
  or iOS; only `tests/test_discover_feed_route.py` calls them. Discovery item
  D6 kept them "for external callers", and none is documented. Decided
  2026-12-09: deleted in E1's pull request (the expansion functions the
  Discover feed uses stay).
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
| 2026-12-09 | Remaining decisions closed with the owner: Q3–Q11 and X1. Compatibility window chosen by the owner: the engine serves the current and the previous contract major, counted in majors, not in time; apps speak one major. Today's Android-reachable routes become contract v0. New item E10 (Q9); E1, E3, E4 and A1 updated with their consequences. P0 done. |
| 2026-12-09 | Engine contract slices E1–E9 and X1 landed on `platform/contract-rework`. W4 (design tokens base layer + accent vectors) and W3 (platform-neutral primitive catalog + Web ↔ SwiftUI mapping) completed. |
| 2026-12-10 | I1 split the iOS package products and connected the station handshake to the app. |
| 2026-12-10 | I2 added native search and catalog Pages over Media. Added the string catalogue generator and verified 76 Swift tests, including the Page and Media client. |
| 2026-12-10 | I3 connected Home, show Pages and podcast Commands to the native tab shell. The Swift suite passed 77 tests. |
| 2026-12-10 | I4 added native Radio over Commands and Media, with occurrence-based queue lanes. The Swift suite passed 79 tests. |
| 2026-12-10 | I5 and A2 exercised shared queue cases in Swift, Vitest and Kotlin/JUnit. |
| 2026-12-10 | I6 added remote transport and state acknowledgements. iOS collection navigation moved to Sync and playback uses the Media channel. I8 added generated native tokens and accent vectors. I9 and X2 captured native backlog and device evidence. |
| 2026-12-10 | W1 separated the four web views from their screen models. The web typecheck and full Vitest suite passed. |
| 2026-12-10 | W2 connected the four web content models to Pages. The 108 focused engine checks and the 2,121 web unit tests passed. |
| 2026-12-10 | A1 switched Android Auto's station browse reader to typed Pages and Sync and moved online selections to Media. |
| 2026-12-10 | E10 regrouped the base and product services. Two independent reviews covered engine/web and native clients, then rechecked compatibility and state fixes. The native backlog retains physical-device acceptance, including head-unit and cross-device scenarios. |
| 2026-12-11 | Recorded v0 route replacements and remaining TV consumers, narrowed Swift generation to iOS consumers, and documented the review follow-up. |
| 2026-12-11 | Migrated Android-reachable podcast download and unfollow to Commands where Pages supply a Ref. Connected iOS offline copies to a background URLSession and recorded the PR #622 build, emulator, and physical search evidence. |
| 2026-12-11 | Recorded the physical iPhone walkthrough, defined the product primitives and scoped I10 around finding, playing and returning. |
| 2026-12-11 | Implemented I10 and checked the native navigation and playback paths on the iPhone. |
| 2026-12-11 | Added I11 queue editing, reused the shared request verbs and labels, and covered occurrence edits and shuffle with Swift tests. |
| 2026-12-11 | Made queue section order and visibility executable from the same rule source for Solid and SwiftUI. |
| 2026-12-11 | Added I12 collection actions and native playlist editing. Pages expose canonical collection keys, and Commands share playlist persistence and events with the web routes. |
| 2026-12-11 | Added I13 music discovery and releases to the native search and Home flows. Versioned Pages and Commands reuse the v0 feed and feedback operations. |
| 2026-12-11 | Added I14 podcast browsing and resume on iOS. The directory shares provider services with v0, and a generated policy supplies the position rules to Swift and web. |
| 2026-12-11 | Added I15 Now Playing lyrics on iOS. Exact-file and item Refs resolve through the existing library lookup, and catalog lyrics use the existing metadata lookup. |
| 2026-12-12 | Added I16–I20. Autoplay reads the existing account preference and plans through Commands. Lyrics offset reads and writes resolve the same recording. Station downloads expose typed rows and reuse the acquisition queue. Search history and collection filtering apply shared policies on the device. |
| 2026-12-12 | Added I21–I25. Library exposes albums and artists over cached Sync membership. Device appearance uses shared colour rules. Native Settings writes the account's Autoplay default for future playback. |
| 2026-12-12 | Added I26–I28. Songs use shared sort and file-filter rules, playlist order writes use Sync snapshots, and native Settings can change recommendation learning or clear the account's profile. |
| 2026-12-12 | Added I29 and I30. The native playlist picker reads member artwork through Media and saves the shared cover preference. Settings and Podcasts use the same account storefront write. |
| 2026-12-12 | Added I31–I33. Native music search adds result categories, podcast show filtering reads episode titles from Pages and station files from Sync, and the station duplicates playlists in a single write. |
| 2026-12-12 | Added I34–I36. Native Albums sorts and filters a cached collection, song metadata writes address an exact station file, and administrators can change the station's downloader preferences from iOS. |
| 2026-12-13 | Added I37–I39. Native Search can query YouTube or open an exact video, song menus use the system share sheet, and Settings can revoke the account's paired devices. |
| 2026-12-13 | Added I40–I42. Settings manages local copies, song menus can send a track to a receiver, and catalog download ambiguity opens a native version picker. |
| 2026-12-13 | Added I43. Native playback submits measured listening and direct search intent through the account's existing Discovery learning setting. |
| 2026-12-13 | Added I44. Completed native iOS feature parity (additive v1 auth & playback-settings routes, Scrobble/Migration/StationAdmin contracts, shared ReplayGain loudness/karaoke/track-share policies and custom theme test vectors, `SoundsibleDesign` primitive catalog and custom theme palette, hardened `SoundsibleCore` clients and DJ engine, 60fps karaoke lyrics, persistent Connect remote control & transfer, 4-mode onboarding, searchable Settings & admin surfaces, `soundsible://` deep links, Siri App Intents, and CoreSpotlight library indexing). |
| 2026-12-19 | Added I45. The iOS rework adopts the shared design system, the web's navigation and player model, and a layered app target; see the [rework handoff](../ios/REWORK_HANDOFF.md). |
| 2026-12-19 | Added I46 (Siri on iOS) and recorded that a CarPlay app is not planned. |
| 2026-12-21 | iOS pairings older than app access (before 0.51.0) are upgraded once to the scopes a new visible-code pairing gets (`library:write`, plus `download:configure` for an administrator), so an iPhone paired by QR is fully functional without pairing again. The maintainer's iPhone, paired on 2026-12-13, had `library:read` and `playback:control` only and hid Like, Add to playlist and selection. |

## Sources

- Airbnb Engineering, [A Deep Dive into Airbnb's Server-Driven UI System](https://medium.com/airbnb-engineering/a-deep-dive-into-airbnbs-server-driven-ui-system-842244c5f5); InfoQ, [Airbnb's server-driven UI](https://www.infoq.com/news/2021/07/airbnb-server-driven-ui).
- Dropbox Tech, [The (not so) hidden cost of sharing code between iOS and Android](https://dropbox.tech/mobile/the-not-so-hidden-cost-of-sharing-code-between-ios-and-android); InfoQ, [summary](https://www.infoq.com/news/2019/11/mobile-share-code-costs/).
- SoundCloud, [Service Architecture — Part 1: Backends for Frontends](https://developers.soundcloud.com/blog/service-architecture-1); Phil Calçado, [The Back-end for Front-end Pattern](https://philcalcado.com/2015/09/18/the_back_end_for_front_end_pattern_bff.html); Sam Newman, [Backends For Frontends](https://samnewman.io/patterns/architectural/bff/); InfoQ, [SoundCloud BFF](https://www.infoq.com/news/2021/09/soundcloud-bff).
- Kotlin, [Kotlin/Native target support](https://kotlinlang.org/docs/native-target-support.html).
- Thoughtworks Technology Radar, [Server-driven UI](https://thoughtworks.com/radar/techniques/server-driven-ui).
- Figma / designsystems.com, [How Spotify's design system goes beyond platforms](https://www.designsystems.com/how-spotifys-design-system-goes-beyond-platforms/).
- [Style Dictionary](https://github.com/amzn/style-dictionary).
- Capacitor, [Configuration](https://capacitorjs.com/docs/v5/config) (`server.url`); Capawesome, [The right way to update your Capacitor app remotely](https://capawesome.io/blog/the-right-way-to-update-your-capacitor-app-remotely/).
