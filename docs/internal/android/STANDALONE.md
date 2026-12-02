# The phone library in Soundsible for Android

The Android APK supports two exclusive libraries. Existing installations open
the station library by default. From the connection screen, or from Settings
→ Library source, the user can choose the phone library. Choosing a library
is independent of signing out. The station account and its completed offline
copies remain available on return. A device-only collection has no account.

## Runtime boundaries

- `AppModePlugin` changes the persisted mode and invalidates the native session
  generation. `EngineConnection` retires the station transport without changing
  the saved origin or cookie. `PlaybackService` closes the outgoing programme
  before the UI mounts the incoming collection. A mode change also stops station
  downloads in progress; completed copies remain available.
- `NativePlayerShell` mounts the shared Solid UI, creates the native-backed
  player store and owns its disposal. Station authentication, events and
  offline copies live in the station adapter. Installation preferences and the
  shared feature checks are independent of either catalog. The phone adapter uses the typed
  `SoundsibleLibrary` bridge and does not create an HTTP session.
- The package declares Internet access for the station library. Device mode
  rejects engine transport and artwork proxy requests, does not create the
  station presence session, and resolves media through private files. Public
  Live relay and artwork transport use the same station generation fence.
  Shared UI requests cannot fall back to browser fetch in the Android host.
- `DeviceLibrary` owns its SQLite catalog and managed audio. The picker grants
  access to selected documents during import. Each completed file is keyed by
  its digest, tagged and committed independently. Duplicate bytes resolve to one
  file. Artwork is reduced and served through the local WebView resource handler.
  This storage is independent of the station's account-scoped `OfflineStore`.
- One `PlaybackService` owns the Media3 session, PCM path and bounded queue for
  both libraries. `DeviceProgram` resolves file IDs at open time and journals
  the queue, position, repeat and shuffle off the playback thread. The phone
  programme restores paused. Playback continues when the UI is hidden.
- The phone library handles locally imported music. Acquisition, Discover,
  Radio, DJ, podcasts, Live and Android Auto library browsing require a station
  in this cut. The programme contract and PCM path are the integration points
  for future on-device analysis or mixing.

## Validation

Build the regular development APK with `python scripts/android.py build`.
`DeviceLibraryTest` joins the normal Android shards. To run it in isolation,
prepare the bundle and use the integration runner with the class filter:

```sh
python scripts/android.py prepare
env 'ORG_GRADLE_PROJECT_android.testInstrumentationRunnerArguments.class=com.soundsible.android.DeviceLibraryTest' python scripts/android.py integration
```
