# Siri on iOS (2026-12-19)

How the iOS app is reached by voice, why it is built this way, and what is
still unverified. Platform item I46; the user guide is
[IOS.md § Siri](../../IOS.md#siri).

## Constraints

The app is sideloaded with a free Apple ID and the owner does not pay for the
Apple Developer Program (decided 2026-12-19, with the CarPlay app dropped for
the same reason). The owner's iPhone 14 runs iOS 27 and cannot run Apple
Intelligence. That leaves one route into Siri:

| Route | Needs | Used |
| --- | --- | --- |
| App Shortcuts (App Intents) | Nothing: any signing, classic Siri, every iPhone | Yes |
| SiriKit `INPlayMediaIntent` ("play X", default media app) | The Siri capability, paid accounts only | No |
| iOS 27 `.audio` schemas + MediaIntents `AudioSearch` | Apple Intelligence ("Siri AI") hardware | Not yet, see open items |
| CarPlay app | `carplay-audio` entitlement, paid accounts only | No |

Transport needs nothing at all: "pause", "next song", "go back" and volume are
sent by Siri to the Now Playing app through `MPRemoteCommandCenter`.

## Design

- **Background launch.** Siri and Shortcuts start the app with no scene.
  `SoundsibleApp.init` builds `AppModel` and hands it to `SiriActions`;
  `AppModel.ensurePrepared()` adopts the stored pairing and the cached
  collection once per process, with no network, so a request in a car out of
  range still finds the library. `ensureSessionRefreshed()` runs the handshake
  for the actions that depend on account scopes (Favourites, DJ, playlists).
- **Intents** (`Services/Siri/SiriIntents.swift`) only describe actions; the
  ones that change what sounds adopt `AudioPlaybackIntent` so they run in the
  background and may activate audio. `SiriActions` does the work against the
  same stores and player the screens use, and returns the sentence Siri says.
  Every station read has a 6-second deadline and falls back to the offline
  copies.
- **Names in phrases.** `PlaylistEntity`, `ArtistEntity`, `AlbumEntity` and
  `PodcastShowEntity` come from `SiriVocabulary`, projected from Sync once per
  collection change. `SoundsibleShortcuts.updateAppShortcutParameters()` runs
  only when a name changed. Artists and albums are taught by name up to the
  150 largest; any other is still found when typed or asked in a follow-up.
- **Matching** spoken names is a shared rule, `SpokenNameMatch` in
  `SoundsibleCore` (Linux-tested): library folding, punctuation as spaces,
  exact > prefix > contained > shared words, detail (album artist) as a tie
  breaker.
- **Search** goes through the engine's search Page, so the station decides what
  matches, as on the Search screen. Offline, it matches downloaded songs.
- **Phrases and answers** live in `scripts/ios_siri.mjs`. `ios_strings.mjs`
  writes the `native.siri.*` strings, `AppShortcuts.xcstrings` and the
  generated `SoundsibleShortcuts.swift`, whose English phrases are the
  catalogue's keys; CI checks all three. Apple allows ten App Shortcuts, one
  parameter per phrase, and the app name in every phrase.
  `INAlternativeAppNames` adds "Sound Sible" for recognisers that split the
  name.

## App Shortcuts

| Intent | Example (es) |
| --- | --- |
| `PlayPlaylistIntent` | Pon *lista* en Soundsible |
| `PlayArtistIntent` | Pon a *artista* en Soundsible |
| `PlayAlbumIntent` | Pon el disco *álbum* en Soundsible |
| `PlayShelfIntent` | Pon mis favoritos / mi biblioteca / mis descargas en Soundsible |
| `ContinueListeningIntent` | Sigue escuchando en Soundsible |
| `PlayLatestEpisodeIntent` | Pon el último episodio de *podcast* en Soundsible |
| `SearchAndPlayIntent` | Busca en Soundsible → «¿Qué quieres escuchar?» |
| `StartRadioIntent` | Pon una radio en Soundsible |
| `FavouriteCurrentSongIntent` | Me gusta esta canción en Soundsible |
| `StartDjIntent` | Activa el modo DJ en Soundsible |

Shortcuts-only actions: add the playing song to a playlist, pause, next,
previous, shuffle, sleep timer. **Settings → Playback → Siri & Shortcuts**
shows two Siri tips and a link to the app's page in Shortcuts.

## Verification

| Check | Status |
| --- | --- |
| `SpokenNameMatch` tests (Docker `swift:6.3`) | pass |
| `ios_strings.mjs --check` | pass |
| App build (`ios-build.yml`) | see the pull request |
| Shortcuts app lists the ten shortcuts in the phone's language | pass (iPhone 14, iOS 27.3, English, 2026-12-19): playlists, artists, albums, the three shelves and podcast shows appear as parameterised tiles |
| Settings → Playback shows the Siri section and opens the Shortcuts app | pass (same device) |
| Keep listening, app killed | pass: resumes the station's last song; falls back to shuffled favourites when that song is not in the synced collection |
| Playlist, artist, album, downloads shelf, latest podcast episode, app killed | pass |
| Start a radio, app running | pass |
| Start DJ mode, app killed | pass after the `DjWorkClient` fix below (the first plan took 8.8 s); failed with 409 `obsolete_work` before it |
| Like this song | on a pairing without `library:write` (the phone's had `library:read` and `playback:control` only, until the station upgraded pairings older than app access) Siri answers that the iPhone can play the library but not change it, as the player hides its heart: pass; with write access: pending |
| Search and play | pending: needs typed or spoken text, which cannot be driven from Linux |
| Shortcuts with the phone locked | pending |
| Each phrase by voice, Spanish Siri, in the car over CarPlay | pending (owner) |

Voice cannot be driven from Linux. The Shortcuts app can: open it with
`scripts/ios_device.sh`, tap a Soundsible shortcut, then read
`scripts/ios_device.sh logs` (category `playback`) and the Now Playing state.

The first DJ start after every relaunch failed with 409 `obsolete_work`, in the
app as well as from Siri: `DjWorkClient` kept its work client name in
`UserDefaults` while counting epochs from zero in each process, and the engine
refuses an epoch lower than the last one it saw for a name. The name is now new
in every process, as on the web and Android.

When the anisette servers built into plumesign are down (`Anisette error:
Request Error error decoding response body`), `scripts/ios_device.sh install`
cannot sign. On 2026-12-19 both were down while `https://ani.sidestore.io`
answered; a local proxy that forwarded plumesign's anisette requests there
(`HTTPS_PROXY` plus `SSL_CERT_FILE` with a throwaway CA) got the install
through. It is not kept in the repository.

## Open items

- iOS 27 `.audio.playAudio` with an `IntentValueQuery` over `AudioSearch`
  would let Siri AI play without fixed phrases. It needs a device with Apple
  Intelligence to verify; adopt it behind `#available(iOS 27, *)` if one
  becomes available.
- Donating played playlists and albums (`IntentDonationManager`) would feed
  Siri Suggestions; not done.
- A CarPlay Dashboard widget (iOS 26, no entitlement) needs a widget
  extension and an App Group; not done.
