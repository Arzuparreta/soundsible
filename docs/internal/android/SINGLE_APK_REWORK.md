# Single Android APK: rework handoff for PR #584

Historical design proposal written against `223523db`. The current runtime
and test entry points are in [STANDALONE](STANDALONE.md).

## The question

PR #584 builds a second APK (`com.soundsible.android.standalone`) that plays a
private library on one phone. The alternative: ship **one** APK,
`com.soundsible.android`, that runs either as the station client or as the
on-device library, chosen at runtime, with the largest possible share of code
between the two.

## What PR #584 already shares, and where it forks

The fork is narrower than two APKs suggest. Almost every fork point is a
build-time switch that can become a runtime switch.

| Area | PR #584 today | Single APK needs |
| --- | --- | --- |
| Web UI | Same Solid shell, routes, rows, menus and player. `mobile/main.tsx` already lazy-imports `Standalone` or `AndroidStart` behind `__ANDROID_STANDALONE__`. | Replace the compile-time constant with a mode read from native at startup. Both chunks ship. |
| UI gating | 44 `localCollection()`/`supportsDestination()` checks in 15 files, next to 5 older `offlineOnly()` checks that express the same idea ("this library is held on the device"). | One declarative feature set on `PlayerPlatform` (see below). |
| Settings | Separate `StandaloneSettings` with only appearance. | Shared `Settings`, sections filtered by the feature set, plus a mode section. |
| Plugins | `MainActivity` registers `StandaloneLibraryPlugin` **or** `EnginePlugin`/`ImportPlugin`/`OfflinePlugin`, and installs one of two `BridgeWebViewClient`s. | Register all plugins; one `WebViewClient` that serves both `/__local-artwork/` and `/__engine/`. |
| Playback service | Second service, `StandalonePlaybackService` (277 lines, plain `ExoPlayer`, own continuation deque, own SQLite checkpoint). The standalone manifest removes `PlaybackService`. | One service: `PlaybackService` gains a device source. `StandalonePlaybackService` is deleted. |
| `PlaybackPlugin` | `BuildConfig.STANDALONE` picks the service, fixes generation at `0`, and 6 methods start with `rejectConnectedOnly`. | Plugin always binds `PlaybackService`; mode checks move into the service's command handler, in one place. |
| Catalog | `StandaloneLibrary`: SQLite `standalone-library.db`, digest-keyed files in `files/library-audio`, artwork in `files/library-artwork`. | Unchanged code, renamed `DeviceLibrary`. Stays separate from `OfflineStore` (see "Storage"). |
| Manifest | `src/standalone/AndroidManifest.xml` removes INTERNET, CAMERA, ACCESS_NETWORK_STATE, FOREGROUND_SERVICE_DATA_SYNC, Auto metadata, deep links, `PlaybackService`, `OfflineService`, `PairingScanActivity`, `CarArtworkProvider`. | Main manifest only. |
| Gradle | `-PsoundsibleStandalone=true` sets the application ID, `BuildConfig.STANDALONE`, the manifest, a test source set, the `libjingle_peerconnection_so.so` exclusion and a `packageRelease` guard; `build-info.json` must agree. | All removed. |
| Scripts / CI | `android.py standalone` and `standalone-test` each run `prepare` and Gradle again; CI builds a second APK in the build job and runs `standalone-test` on shard 0. | One build. The standalone instrumentation class joins the normal shards. |

Verdict: **feasible.** The UI side is already one bundle in all but name. The
native side has one real fork, the second `MediaSessionService`, and merging it
into `PlaybackService` is also what gives the on-device mode the PCM pipeline,
audio focus, notification, Android Auto plumbing and continuation that the
connected client already has. The rest is deletion.

## Proposed architecture

### Mode

- One native value, `mode`: unset, `device` or `station`. Stored in
  SharedPreferences by a small `AppModePlugin` (`mode()`, `setMode()`).
- Upgrade path: an install whose `engine` preferences hold an origin is
  `station` without asking. Existing users never see the chooser.
- First run with no mode: the existing unconfigured screen in `AndroidStart`
  (the station form) gets one more action, "Use music on this phone", which
  sets `device`.
- The modes are exclusive. One program at a time, one collection at a time. A
  queue never mixes device songs and station songs.
- Switching (from Settings, in both directions) stops the program, advances
  the program generation, and unmounts one composition before mounting the
  other. It does not sign out of the station and does not delete offline
  copies or the device library; switching back finds both. Today
  `EngineConnection` advances the generation only through
  `configure()`/`clearSession()`; a switch needs a generation step that keeps
  the stored session (needs a design check in `EngineConnection`).
- In `device` mode nothing station-side runs: no `NativeDeviceSession`
  presence socket, no `OfflineService` work, no Radio/Autoplay/DJ/preview/Live
  programs, no transport created by `EngineConnection`.

### Native

1. **One service.** `PlaybackService` resolves library rows by mode.
   Library rows already cross the bridge as `source: "local"` in both
   editions, and the UI does not need a new value. The difference is native:
   - `ProgramQueue.items` splits into per-store resolvers. The station
     resolver is today's code (stream URL, offline copy through
     `OfflineDataSource`, cookie check). The device resolver is
     `StandalonePlaybackService.items`: id must be a known digest in
     `DeviceLibrary`.
   - Each `MediaItem` carries the store in its extras (`soundsible_store`:
     `device` | `station`). The media source factory routes `device` items to
     a `DeviceDataSource` that maps the id to the file **at open time**, as
     `OfflineDataSource` does, so a song removed from the library mid-queue
     fails cleanly instead of playing a stale path.
   - `ProgramQueue.edit`'s first `require` (cookie or offline profile) moves
     into the station resolver, so device edits use the same overload that PR
     #584 already added (`edit(player, args, additionsFor, …)`).
   - The device queue continuation uses `PlaybackService.QueueContinuation`,
     not the second deque in `StandalonePlaybackService`.
   - The device checkpoint (SQLite `playback` table, written on changes and
     every 5 s while playing, restored paused) becomes a mode-scoped component
     of `PlaybackService`, active only in `device` mode. Station mode keeps its
     current resumption through Core.
   - Commands that only exist for a station (`radio`, `autoplay`, `dj*`,
     `live*`, `deviceRename`, previews, `metadata`) are rejected by the
     service's command handler in `device` mode. The 6 `rejectConnectedOnly`
     guards and the `controls` list in `PlaybackPlugin` derive from the same
     mode.
2. **Device mode audio goes through the shared PCM path.** Device rows carry
   no `loudness_lufs`, so `ProgramPcmProcessor` passes them through; levelling
   and DJ mixing start to work for device songs only once something measures
   them on the phone (PR #584 already names this as the integration point for
   local radio and DJ).
3. **Android Auto.** `ProgramCarLibrary` is Core-backed. In `device` mode its
   root must come from `DeviceLibrary.snapshot()` (songs, albums, playlists)
   instead of Core. First cut may be songs and playlists only.
4. **`MainActivity`.** Register `StandaloneLibraryPlugin` (renamed
   `DeviceLibraryPlugin`) together with the others; merge the two
   `shouldInterceptRequest` bodies.
5. **Storage.** `DeviceLibrary` stays apart from `OfflineStore`.
   `OfflineStore.bind()` clears every copy when the origin/account profile
   changes; device songs belong to nobody's account and must survive any
   station change. Rename `standalone-library.db` → `device-library.db` and
   the folders to `device-audio`/`device-artwork`; no migration, since only
   development APKs with another application ID ever wrote them.
   Possible later sharing: both stores commit a digest-named file atomically
   and read tags with `MediaMetadataRetriever`; extract that helper only if
   it stays smaller than the two copies.

### Web UI

1. `mobile/main.tsx` reads `AppModePlugin.mode()` and renders a small root
   that holds the mode signal: chooser (the `AndroidStart` unconfigured
   screen), `DeviceApp`, or `AndroidStart`. `__ANDROID_STANDALONE__` and its
   Vite `define` are deleted.
2. One composition, two collections. `SharedPlayer.tsx` and `Standalone.tsx`
   both build the program runtime, `createNativeProgramStore`,
   `initNativeStore`, `setPlayerPlatform`, Back handling and
   `<PlayerRoutes/><OverlayOutlet/>`, and both dispose the same way. Extract
   that into one `NativePlayerShell` that takes a collection adapter:
   - station adapter: what `SharedPlayer` passes today (overrides, offline
     state, Core sync);
   - device adapter: `Standalone.tsx`'s `library` plugin calls, `apply()`,
     `update()` and import, moved to `mobile/deviceLibrary.ts`.
3. Feature set instead of scattered checks. `PlayerPlatform` gets
   `features?: ReadonlySet<Feature>` (`discovery`, `search`, `podcasts`,
   `downloads`, `radio`, `dj`, `share`, `editMetadata`, `playOnDevice`,
   `live`, `bookmarks`, `import`), absent meaning "everything" so the browser
   and the station client are unchanged. The 44 `localCollection()` and 5
   `offlineOnly()` checks become `offers('radio')` and so on;
   `supportsDestination()` and the `local` prop of `PlayerRoutes` derive from
   the same set. When local radio or DJ arrive, they turn on by adding a
   feature, not by editing 15 files. The web `ui_build` gzip ceiling applies
   to these shared components: measure before and after with a build of an
   exported copy (never `npm run build` in `ui_web/`), since the PR already
   needed a commit to stay under it.
4. Settings: device mode uses the shared `Settings` filtered by the feature
   set (appearance, language, About) instead of `StandaloneSettings`, plus a
   mode section in both modes ("Connect to a station" / "Use music on this
   phone").

### Build, CI and release

- Delete: `soundsibleStandalone`, `metadata.standalone` and the edition check,
  `src/standalone/AndroidManifest.xml`, the `standaloneAndroidTest` source
  set, the `libjingle_peerconnection_so.so` exclusion, the `packageRelease`
  guard, `android.py standalone`/`standalone-test`, the CI step and artifact,
  and the extra line in `android_ci_shard.sh`.
- `StandaloneTest` moves to `androidTest` as `DeviceLibraryTest` and runs in
  the normal shards (`scripts/android_shards.py` needs its measured duration).
- New tests: upgrade from a configured install lands in `station` with no
  chooser; station → device → station keeps the account and offline copies
  and stops the program; device mode opens no socket (OkHttp event listener or
  `StrictMode` network policy in an instrumented test); a device song removed
  mid-queue fails without playing a stale file; Auto root in device mode.
- Release: device mode ships inside the normal `v*` APK, signed with the
  existing key. PR #584's "development artifact, separate signing" status ends
  with this rework. User-facing docs change with it: `docs/ANDROID_ALPHA.md`
  must describe the mode, and `docs/ROADMAP.md` says under "Product
  boundaries" that "a standalone client that needs no Soundsible server is
  outside scope" — PR #584 as it stands already contradicts that line and does
  not change it.

## What the single APK costs

- **No manifest guarantee of "no network".** The standalone APK proves it at
  install time (no INTERNET permission; `build_standalone()` checks it with
  `aapt`). One APK must declare INTERNET, so the guarantee becomes a tested
  behaviour of device mode, not a property of the package.
- **Size for device-only users.** The standalone build drops
  `libjingle_peerconnection_so.so`. In the local connected debug APK that
  library is 11.5 MB for arm64-v8a and 43.3 MB across the four ABIs,
  uncompressed. The single APK carries it in both modes. ABI splits would cut
  it for everyone and are independent of this rework.
- **Release coupling.** Device mode can no longer ship, or be held back,
  separately from the station client. A device-mode defect rides or blocks
  the next release.

## Order of work

Each step ends green on its own; steps 1–3 can be one block.

1. Native mode (`AppModePlugin`, upgrade rule, generation step on switch).
2. `PlaybackService` device store, `DeviceDataSource`, checkpoint component,
   command gating; delete `StandalonePlaybackService` and the
   `BuildConfig.STANDALONE` branches in `PlaybackPlugin`.
3. `MainActivity` single registration and interceptor; manifest and Gradle
   deletions; renames to `DeviceLibrary*`.
4. UI root with mode, `NativePlayerShell`, device adapter; delete
   `__ANDROID_STANDALONE__`.
5. Feature set replacing `localCollection()`/`offlineOnly()`; shared Settings
   with mode section.
6. Android Auto device root.
7. Tests and CI cleanup; user docs and ROADMAP line.

## Decisions for the maintainer

1. Ship device mode in the next `v*` release once merged, or hide the
   "Use music on this phone" action outside debug builds until community
   acceptance (one `BuildConfig.DEBUG` check, removed later).
2. Exclusive modes (this proposal) or, later, device songs inside the
   station client's library. The second needs a change to the
   [collection contract](../audits/COLLECTION_IDENTITY.md): playlists and
   favourites live on the server, device songs do not.
3. Whether to accept losing the install-time "no network" property.
4. ROADMAP's product boundary: change it or drop the on-device mode.

## Implementation status

| Item | Status |
| --- | --- |
| Native mode, upgrade default, runtime command and transport isolation | Implemented |
| One playback service, queue continuation and device checkpoint | Implemented |
| One plugin registration, package, Android build and test matrix | Implemented |
| Shared Android player composition and library source setting | Implemented |
| Capabilities | Shared feature gates and one client catalog adapter. Station connectivity stays independent. |
| Device Android Auto catalog | Deferred. The station's Android Auto browse and playback contract is preserved. |
| Distribution | One APK. Publication follows the standard Android alpha gates. |

## Independent review disposition

Two Gemini 4 Neon reviews examined the initial implementation in `5497075f`.
The follow-up consolidates native installation preferences and catalog adapters,
gates station features by capability, waits for the device checkpoint before
accepting player commands, and fences station and public relay transports by
generation. Android Auto returns an unsupported result for all station browse
commands in phone mode. Phone mode adds accessible import actions, station-link
confirmation and local artwork for system media controls. Configured stations
can restore ready offline copies while checking the saved session.

The station's existing native planners still share the Media3 service lifetime.
They perform work only in the active station generation. Presence and Live
hosts are created only in station mode. A larger rewrite of the remaining Core
planners would change station transport, DJ and Radio lifecycles without a
verified defect in that boundary. Existing engine reset callbacks were checked
for the reported artwork lock inversion: their blocking engine operations are
outside the artwork lock, and mode plus generation now move atomically.

The shared store still exposes the full player action interface to callers.
The phone adapter supplies its catalog operations and removes station-only
entry points through the feature contract. The native bridge independently
refuses station I/O in phone mode. Bottom navigation editing remains available
for the station layout. A separate local catalog for Android Auto is deferred.
