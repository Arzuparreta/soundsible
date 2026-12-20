# Android port handoff

Current state and way of working. What has been superseded is in
[HANDOFF_HISTORY](HANDOFF_HISTORY.md); the results of each block, in
[EVIDENCE](EVIDENCE.md). Plan and matrix: [PORT_PLAN](PORT_PLAN.md); publication:
[RELEASE_GATES](RELEASE_GATES.md).

## Current decisions

- Parity integrated into `main` through PR #300, with full checks passed.
  Distribution integrated through PR #304 and alpha published. On 2026-10-07 the
  user authorized a new key and merge/publication after all gates were closed.
  Do not publish if the signed APK or the final acceptance fail.
- 2026-10-09: the APK ships in the `v*` release of each version, with the other
  artifacts, not as a separate `android-alpha/*` prerelease (user decision;
  see RELEASE_GATES point 7). The file name already says "alpha".
- The next Android alpha requires interface and feature parity with the mobile
  web player. The APK uses the same Solid shell, routes, player and gestures.
  Native adapters own server setup, Media3 playback, explicit offline copies,
  system media controls, Android Auto, sharing and file selection. The shared
  store runs with native playback commands and leaves the browser audio
  runtime idle. iOS remains a separate Swift client.
- Offline B: explicit copies of acquired music, "Available offline" in
  three-dot menus; no implicit acquisition or auto-eviction. "Save downloads
  offline" (Settings -> This device, off by default) is the user's standing
  request to copy each song they download from the phone.
- Song removal follows the [collection contract](../audits/COLLECTION_IDENTITY.md#removing-a-song-or-its-download).
  After confirming server retirement, Android releases the affected file
  from its playback program and removes any offline copy on that device.
- Pairing QR code = full session of the account that shows it (S2av).
- The maintainer does not have an Android device; do not ask them to connect one to
  close the delivery. The community performs the physical acceptance of listening,
  Bluetooth and car following [ALPHA](../../ANDROID_ALPHA.md#community-testing).
  AVD/CI do not replace that evidence. It is a beta requirement, not an alpha requirement.

## Phone library

Android includes a phone library in the same APK as the station client.
[STANDALONE](STANDALONE.md) describes the runtime and validation. The
[single-APK handoff](SINGLE_APK_REWORK.md) records the original design and
implementation status.

## WebView compatibility floor (web UI step 9)

The installation floor is API 26 (Android 8), aligned with WebView 120 and the
Chrome 120 bundle target. Android 7 cannot install that engine; the earlier
API 24 declaration advertised an unsupported combination. This raises the
installation floor and must carry a major impact label. It is not a release.
Capacitor uses `server.errorPath` for an independent HTML update screen when
the installed provider is too old. It has no JavaScript or external stylesheet.
`scripts/android.py prepare` checks the packaged entry before Capacitor sync.
Local APK/test-APK assembly and lint passed; the separate JVM task passed
102 tests. The actual APK manifest declares API 26 and its ZIP contains the
configured independent update page. Latest-head remote CI and emulator shards
remain required before merge.
Physical old-device acceptance remains distinct from build and emulator results.

The public capability manifest must carry the same minimum and target SDKs as
`android/variables.gradle`. Release recovery on 2026-11-17 found the old API 24
minimum still in `CAPABILITIES.json`; APK verification correctly rejected the
API 26 build. The manifest now records API 26, with a repository regression
checking both SDK fields before another release reaches signed APK verification.

## How work is done (updated 2026-10-06 to go faster without losing quality)

1. **Inventory first, not by discovery.** The list of gaps below comes
   from comparing which texts/actions the web reaches and Android does not
   (`python3 scripts/android_parity_inventory.py`: import reachability from
   `main.tsx` versus `mobile/main.tsx`). The list is closed; no new gaps are opened without checking against it.
2. **Blocks per area, not micro-slices.** Several gaps of the same screen go in
   a single block, with a single commit, one native run and one row in EVIDENCE.
3. **Test pyramid.** Logic and race guards → Vitest/JVM (fast). Native
   test only for what crosses the native boundary or depends on the real Core, and
   **HTTP only** unless the block touches transport (EngineConnection, TLS,
   sockets, WebRTC/relay, streaming/Range). Full TLS runs in the final
   regression, which is the one that gives the guarantee.
4. **Regression targeted by impact radius**: the native classes that use the touched
   code, in a single run. Full main suite + browser4 at the end, once.
5. **Minimal documentation**: one row in EVIDENCE per block (date, commit, tests,
   result, log). `SLICE_*.md` only if there is a design decision to explain.
   No source hashes or JSON per block: the commit already fixes the state.
6. Each validated block ends in commit + push. Gradle only `:app:*`; never
   `npm run build` in `ui_web`.

## Pending parity gaps (inventory 2026-10-06)

- [x] S2aw Song menu: go to artist/album, "Not interested" with reason, play on another device.
- [x] Podcasts: Top/recommended section with subscribe and "Not interested"; "downloaded only" filter in the show.
- [x] Library: sort (A–Z, recent, favourites first), downloaded filter, albums by genre/year.
- [x] Queue: requests after the current song as in the web, clear requests; notice to resume a session from another device (handoff through Core).
- [x] Search: downloading from the catalog goes through the engine check (`/api/catalog/save`) and asks "Choose version" if unsure.
- [x] DJ: "Change session" from a collection (the session becomes that single source).
- [x] Settings: settings search (web index filtered to what Android draws).
- [—] Mute: not ported. On Android, volume and mute belong to the system (keys, controls); the web button
      exists because the browser does not have them.
- [x] DJ "Request all": collection action → Core batch; groups in `autoRoute.requestGroup`,
      removed only when changing session, with loose request and playback kept.
      Profile/direction/add sources keep the groups.
- [x] POST_NOTIFICATIONS: declared; the first offline preparation asks for permission on Android 13+.
      Granting/denying continues the copy; there is no further prompting after denying.
- [→] Public bridge/App Links: moved to RELEASE_GATES (point 9). Needs a permanent key, `assetlinks.json`
      at the root of `Arzuparreta.github.io` and a public APK; the public bridge offers Android opening with the shared capsule. Invitations
      live on each server's domain (not verifiable): their path is SEND, already accepted (S2at).
- [x] DJ negatives: the persistent stream failure (503 on all, both decks) is already in `DjNetworkTest`:
      visible error without hanging, same occurrence and recovery with explicit retry.
- [x] Auto negatives: the car socket stayed dead after retries were exhausted (real failure, fixed with
      a 30 s cooldown like S2aq). Labels of the active programme: `CarDjTest`/`CarEventsTest`.
- [x] Local Core regression (1792), UI (1660), full browser4 and offline/Live restart (4 phases).
- [x] Final main suite in CI: the full local run (211 cases) found fixture
      and shared clock failures; fixed and revalidated by impact radius (EVIDENCE).
      CI of PR #304 and of the published main (88033c20) passed: build/JVM/lint and four shards.
- [x] [PR #300](https://github.com/Arzuparreta/soundsible/pull/300) integrated with `impact:minor`,
      `origin/main` base verified and checks passed.
      `Co-authored-by` credit to emrothenberg in the implementation commit and in the PR.
- [x] Permanent key created outside Git, backup on an independent disk tested;
      secrets in the `android-release` environment, restricted to `main` and, since
      2026-10-09, to the `v*` tags, where `release.yml` builds the APK of each version.
- [x] Distribution implemented and accepted locally: signed release APK,
      update keeping account/settings/offline, installation negatives,
      offline startup/PCM and cold/warm App Links. Evidence in EVIDENCE.
- [x] Publication: [first public alpha](https://arzuparreta.github.io/soundsible.github.io/es/start/#android-title).
      Release workflow 37623396866 passed on main `88033c20`; the exact APK
      was installed and accepted before publishing. Independent `android-alpha/*` channel,
      prerelease, global latest kept. Public download on the ES/EN website.
      Update from that public APK rehearsed locally with a private candidate;
      account/settings/offline copies kept. Evidence in EVIDENCE.
- [x] Domain association published through PR Arzuparreta.github.io #11;
      HTTPS 200/application-json response checked with the correct certificate.

## November alpha audit follow-up

The [27 November audit](ALPHA_AUDIT_2026-11-27.md) led to bounded native
collection playback with continuation, confirmation of the selected Radio
seed, independent downloads and bookmarks refreshes, and catalogue artist
results in Android library search. The Library opens saved artists and albums
through the shared bookmark list, offers playlist creation from the empty
landing page, and receives typed New Releases refreshes. Offline copy changes
are pushed to the WebView. Active copies still use progress polling, and the
foreground transition revalidates local availability.

Oversized local queues retain a short listening history and refill on the
native player, including when the Activity is hidden. The MediaSession size
limits still apply to each batch. The remote device protocol retains its
existing queue window. For an oversized native queue, shuffle continues by
shuffled batches, and repeating the active queue or transferring playback
uses the entries currently loaded in the player.

## Shared mobile interface (2026-11-29)

The APK renders the mobile web interface: `mobile/AndroidStart.tsx` handles the
connection, sign-in and pairing screens and then mounts `mobile/SharedPlayer.tsx`,
which runs the shared Solid shell, routes and player. `mobile/programStore.ts`
maps the native programme into the shared store, and `lib/playerPlatform.ts`
lists what Android supplies instead of the browser: device and server screens,
offline copies, metadata editing, file import, sharing, clipboard, origin,
remote control and the About section. The native screens these replaced are
deleted, with their strings.

The instrumented tests drive the shared interface through
`androidTest/.../SharedUi.java` (navigation, rows, menus, the mini-player and the
full player). Tests that exercise the native service still call the
`SoundsiblePlayback` plugin directly.

Behaviour that now follows the web instead of the former native screens:

- Podcast charts have no "Not interested" action.
- Discover shows no notice when some sources did not answer.
- Normal playback uses the shared queue scrollport, collection disclosure,
  song menu and the Autoplay switch at the end of the queue. The native
  `continuation` command takes only `off` and `follow`, checks the program
  identity and refuses while Radio plays; it preserves current playback, the
  collection and manual requests. Radio starts through the `radio` command,
  which replaces the rest of the collection, keeps manual requests and ends
  `REPEAT_MODE_ALL`. The session codec carries the Radio seed even after the
  corresponding occurrence has left the queue window.
- "Start DJ from this song" starts the session from that song.
- There is no "Only on this device" library view; "Manage offline music" lists the copies.
- A Live listener has no volume slider (the system volume applies).
- Songs still to be matched in the queue have the full song menu.
- Queue occurrences of library songs show the library title.
- Connecting again to the same server stops the programme.

Known fault: a song the server refuses with 403 shows "Unavailable — tap to
retry", although the retry is refused again.

## Commands

- JDK21 `/home/arsu/.cache/soundsible/android-toolchain/jdk`, SDK
  `/home/arsu/.cache/soundsible/android-toolchain/sdk`: export `JAVA_HOME`,
  `ANDROID_HOME` and their `bin` in `PATH` for `prepare` and `integration`.
- Local AVD `soundsible-alpha-api36`: `emulator -avd soundsible-alpha-api36 -no-window -no-audio -no-boot-anim -port 5554`.
- `.venv/bin/python scripts/android.py prepare` and then
  `env 'ORG_GRADLE_PROJECT_android.testInstrumentationRunnerArguments.class=com.soundsible.android.A,com.soundsible.android.B' .venv/bin/python scripts/android.py integration`
  (zsh does not accept the name with dots without `env`). `integration` packages the
  web bundle the last `prepare` built: run `prepare` again after every `ui_web` change,
  or the device runs the old interface. The runner starts the fixtures
  5097/5098/5099 (and the Live relay if needed) and at the end builds the normal APK,
  JVM and lint. 5099 is a plain engine on 15099 behind `scripts/android_tls_proxy.py`,
  which terminates TLS as production proxies do; the engine fixture never serves TLS itself.
  Each fixture engine runs as production does: `patch_process()` and DJ analysis in its worker process.
  JUnit results in `android/app/build/outputs/androidTest-results`.
- UI: `cd ui_web && npm test && npm run typecheck`. Core: `PYTHONPATH=. .venv/bin/pytest -q tests/…`.
- A run that is killed leaves its fixture in `/tmp/soundsible-android-*`. These
  directories fill the `/tmp` tmpfs, and the fixtures then answer 500 with
  "No space left on device"; delete them when no runner is active.
- Disposable fixtures: never the real engine or accounts. A real library wipe
  in the fixture would remove shared audio: do not run it.
- Shard failures and Live silence: artifacts, signals and trace reading in
  [CI_DIAGNOSTICS](CI_DIAGNOSTICS.md). A passing retry does not identify the cause.

### DJ PCM instrumentation

`DjSharedTempoTest` captures the native post-DSP output and still fails on
capture loss. Its dedicated 128-block queue absorbs emulator scheduling bursts,
and the test decodes PCM after collection. The Live subscriber uses the
existing eight-block queue. A JVM test holds the consumer with a latch and
verifies that all 128 queued blocks are delivered in order.
