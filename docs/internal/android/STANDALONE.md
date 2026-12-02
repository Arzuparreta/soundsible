# Android standalone development edition

The standalone APK is a single-device music player with a private catalog.
It starts in the shared Solid UI and requires no account, instance address,
server process or network permission. It has its own Android application ID
and storage. This is a development artifact for review.

[SINGLE_APK_REWORK](SINGLE_APK_REWORK.md) proposes folding this edition into
the main APK as a runtime mode. Its catalog, checkpoint and import rules below
stay; the separate application ID, manifest and playback service go.

## Boundaries

- The application picks its composition at build time. The standalone host
  binds the native program transport and a typed collection bridge. It
  shares the shell, library routes, rows, playlists and player. Its catalog
  mutations go directly to Kotlin, with no HTTP transport or fake session.
- The catalog uses SQLite and private managed copies. The Android picker
  grants access to the chosen documents during import. Each completed file
  is keyed by its digest, tagged and committed independently. Duplicate
  bytes resolve to one file. Embedded artwork is reduced on import and
  served to the WebView through a private resource handler.
- A Media3 session owns audio and the queue. The standalone service resolves
  private files directly and uses the existing program protocol and editing
  rules. Media3 keeps playback active when the window is hidden. Catalog
  reads and imports happen on request. No service is scheduled at boot and
  no worker scans folders in the background.
- A native checkpoint stores queue occurrences, selection, progress,
  repeat and shuffle in SQLite. It is written on changes and periodically
  during playback. Reopening restores the selection paused. An interrupted
  import can be repeated to pick up completed files without duplicating them.
- No acquisition, online search, Discover, Radio, DJ, podcasts, Live,
  connected profiles or Android Auto in this cut. For future local radio
  and DJ, the available native mix pipeline and typed program contract are
  the integration points. Local planning and analysis still need their own
  implementations and measured startup and listening performance.

## Review build

With the connected port's toolchain and UI dependencies installed, run
`python scripts/android.py standalone`. The output is
`android/app/build/outputs/standalone/Soundsible-Android-Standalone-Dev.apk`.
The Android CI also attaches this APK as its own development artifact.
Public signing and distribution stay separate from the connected release.

Use `python scripts/android.py standalone-test --serial <emulator>` to
exercise the packaged UI on a disposable device. The test imports a generated
audio fixture, checks duplicate handling and the playlist dialog, and verifies
native playback and the saved position without a fixture server.
