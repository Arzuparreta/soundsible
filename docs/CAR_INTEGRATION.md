# Car Integration

[Back to guides](README.md)

Soundsible has three car-facing layers in its implementation and plans:

> The native iOS app has run on an iPhone. The native car controls still need
> a physical CarPlay run. A CarPlay app of its own is not planned; see
> [CarPlay Target](#carplay-target).

1. **Phone native player surfaces**: Bluetooth, USB, lock screen, and car media screens that mirror the phone's Now Playing state.
2. **Native companion apps**: iOS first, Android later.
3. **Official projection surfaces**: CarPlay and Android Auto.

The web player now owns the fast path through the browser Media Session API. That improves metadata and controls for phone-native media surfaces, but it does not make the PWA a CarPlay or Android Auto app.

## Current Web / Bluetooth Layer

The web player publishes absolute Media Session artwork URLs, playback state, position state, and handlers for:

- play
- pause
- next
- previous
- seek backward / forward
- seek to position

This is the best available path for Safari/Chrome lock screens, Bluetooth controls, USB media surfaces, and car-native "Now Playing" views that mirror the phone. It is still browser-mediated, so individual cars and browser versions may differ.

## API Contract

Native car clients should start with:

```text
GET /api/car/home
GET /api/car/items/<item_id>
```

These endpoints require `library:read` or an owner token. In advanced/headless compatibility mode, trusted LAN/Tailscale clients are also allowed.

Every returned item uses this stable shape:

```json
{
  "id": "track-or-collection-id",
  "kind": "track",
  "track_id": "optional-library-track-id",
  "title": "Title",
  "subtitle": "Artist - Album",
  "artist": "Artist",
  "album": "Album",
  "duration_sec": 180,
  "artwork_url": "/api/static/cover/<track_id>",
  "stream_url": "/api/static/stream/<track_id>",
  "is_browsable": false,
  "is_playable": true
}
```

Acquired podcast items also include `podcast_feed_id` and
`podcast_episode_guid` when present in library metadata. Native clients use
that identity for episode progress; `stream_url` still addresses the acquired
file. Local filesystem paths are never part of the car response.

Root collections:

- `recently-played`
- `favourites`
- `playlists`
- `podcasts`
- `radio`
- `all-tracks`

Playlist IDs are encoded as `playlist:<url-encoded-name>`.

## Native iOS companion

The native iOS client lives in [`ios/`](../ios) and is documented in
[IOS.md](IOS.md).

- Pairs through the existing flow and keeps the paired-device token in the Keychain.
- Browses content through Pages and the account's collection through Sync.
- Plays station Media URLs through `AVPlayer`, with background audio enabled.
- Publishes `MPNowPlayingInfoCenter` and handles `MPRemoteCommandCenter`.
- Registers as `device_type: "ios"` and publishes state to `/api/playback/state`.

Two things the original sketch did not say, and both matter:

`AVPlayer` opens a stable Media URL with the paired device's read-only media
key. The engine resolves audio and serves byte ranges when the player opens it.

**Now Playing is not a formality.** A head unit's progress bar only moves if
`MPNowPlayingInfoPropertyElapsedPlaybackTime` and
`MPNowPlayingInfoPropertyPlaybackRate` are both published, and head units draw
their buttons from which `MPRemoteCommand`s are enabled — so commands the queue
cannot honour are disabled rather than left on.

## CarPlay Target

**Not planned.** A CarPlay app needs the `com.apple.developer.carplay-audio`
entitlement. Apple grants it after reviewing a request, only to members of the
paid Apple Developer Program; a free Apple ID cannot sign an app with it, and
the official guide's testing path (CarPlay Simulator, iOS 27 and later) also
needs a Mac with the iPhone attached. Soundsible is distributed by sideloading
with a free Apple ID (see [IOS.md](IOS.md)) and does not pay for the
membership, so the CarPlay app is out of scope.

This costs less than it sounds. A CarPlay app would add **browsing your library
on the car screen**. Everything else a car shows — title, artist, artwork, a
progress bar that tracks, transport buttons on the wheel, and Soundsible in
CarPlay's Now Playing screen — comes from `MPNowPlayingInfoCenter` and
`MPRemoteCommandCenter`, is implemented without that entitlement, but has never
been tested in the native Soundsible app on a device.

Choosing music in the car goes through **Siri** instead: App Shortcuts that
carry playlist, artist, album and podcast names in their phrases, which need no
entitlement (see [IOS.md](IOS.md#siri)).

## Android Target

The [Android port](internal/ANDROID.md) currently has only a development shell. Android
Auto is required by the port plan but is not implemented or validated.

The later Android app should expose the same `/api/car/*` tree through Media3 `MediaLibraryService` and `MediaSession`. Android Auto and Android Automotive OS can then render the browse/playback UI from the native Android media session.
