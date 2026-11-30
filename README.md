<div align="center">

# Soundsible

<img src="branding/logo-app-rounded.png" alt="" width="96">

**Free, self-hosted music experience with everything baked on a single service**

[Install](#install) · [Devices](#devices-roadmap) · [FAQ](#faq) · [Documentation](#documentation) · [Website](https://arzuparreta.github.io/soundsible.github.io)

</div>

Soundsible is an end to end self hosted solution to replace paid streaming. It searches YouTube with yt-dlp and delivers the whole Spotify-like experience around that. It needs no
streaming subscription and no account with any service, and it is free and
open source (MIT).

<picture><source media="(prefers-color-scheme: light)" srcset="docs/images/readme-light.png"><img src="docs/images/readme-dark.png" alt="Soundsible desktop library with the player docked on the right, and the mobile music library overlapping the right side of the Songs list" width="100%"></picture>

<details>
<summary>More screenshots: search, library and mobile lyrics</summary>

<picture><source media="(prefers-color-scheme: light)" srcset="docs/images/screenshots/light/desktop-search.webp"><img src="docs/images/screenshots/dark/desktop-search.webp" alt="Search results for an artist, their songs and albums" width="49%"></picture>
<picture><source media="(prefers-color-scheme: light)" srcset="docs/images/screenshots/light/desktop-library.webp"><img src="docs/images/screenshots/dark/desktop-library.webp" alt="Music library on desktop" width="49%"></picture>
<br>
<picture><source media="(prefers-color-scheme: light)" srcset="docs/images/screenshots/light/mobile-library.webp"><img src="docs/images/screenshots/dark/mobile-library.webp" alt="Music library on a phone" width="32%"></picture>
<picture><source media="(prefers-color-scheme: light)" srcset="docs/images/screenshots/light/mobile-now-playing.webp"><img src="docs/images/screenshots/dark/mobile-now-playing.webp" alt="Mobile player showing time-synced lyrics" width="32%"></picture>

</details>

<sub>The music in the screenshots is CC BY, from Jamendo: [credits](ui_web/showcase/CREDITS.md).</sub>

## How it works

- **Server -** the Soundsible engine. It searches, downloads, stores your
  library and serves the player
- **Clients -** PWA, native Android is an alpha
- **Sources -** YouTube and YouTube Music — played straight away or
  downloaded to the server
- **Your data** — library, playlists, favourites, history and recommendations
  stay on the server, separately for each account

## Features

| | |
| --- | --- |
| **Search and play** | Search YouTube and YouTube Music, or paste a link. Play a result at once, save it to your library to stream later, or download it to the server |
| **Endless autoplay** | Autoplay continues when your queue ends; Radio plays endlessly from one song. Recommendations learn from your listening, on your server only, and can be turned off. |
| **Recommendations engine** | Recommendations learn from your listening, on your server only, and can be turned off. |
| **DJ mode** (beta) | Plays an automatic mixed set: it measures each song's tempo, beat grid and key and blends between them. [DJ guide](docs/AUTO_MODE.md) |
| **Lyrics** | Wide lyrics coverage with a range of open source providers |
| **Podcasts** | Search, explore charts by country, subscribe and play episodes. |
| **Scrobbling** | Reports what you listen to, from any device, to ListenBrainz, Last.fm or Maloja. Off until you connect one. [Scrobbling guide](docs/SCROBBLING.md) |
| **Import** | Bring playlists and saved songs from Spotify or Apple Music exports; Soundsible finds each song. [Import guide](docs/MUSIC_MIGRATION.md) |
| **Live** | Broadcasts what you are playing to a public web room anyone can open without an account. [Live guide](docs/LIVE.md) |
| **Accounts** | Each person gets their own library, playlists, queue and history. Files are shared, so nothing downloads twice. |
| **Languages** | English, Spanish, French and Chinese. |

## Devices roadmap

| Device | How you listen | Status |
| --- | --- | --- |
| **Any browser** | Through the webapp or PWA |
| **Windows 11** (x64, ARM64) | [Desktop app](docs/DESKTOP_BETA.md) that runs the server on that PC, or connects to one you already run. | Beta. Unsigned, so Windows warns about an unknown publisher. |
| **Android** | APK attached to every [release](https://github.com/Arzuparreta/soundsible/releases); [install notes](docs/ANDROID_ALPHA.md). Offline copies and Android Auto. | Alpha. Tested on an emulator; Bluetooth and individual cars unverified. Manual updates. |
| **iPhone / iPad** | A [native app](docs/IOS.md) exists but has never been run on a real device, I need contributors that want to port it. | Native app unverified. |
| **Other music apps** | Any app through [OpenSubsonic](docs/OPENSUBSONIC.md) can play your library but search, downloads and DJ stay cannot be used through. | Depends on the app. |
| **macOS, Linux** | No app: run the server natively or with Docker and use the browser/PWA. | — |

## Install

| You want to run it on… | Use |
| --- | --- |
| A server, NAS or Raspberry Pi | [Docker](docs/DOCKER.md) — prebuilt images for amd64 and arm64. |
| Linux, macOS or Windows, from source | [Native install](docs/INSTALL.md#2-install-on-your-computer) — Python, Node.js and FFmpeg. |
| Windows, without a terminal | The [desktop app](docs/DESKTOP_BETA.md) installer from the [releases](https://github.com/Arzuparreta/soundsible/releases). |

The quickest start, with Docker:

```bash
curl -O https://raw.githubusercontent.com/Arzuparreta/soundsible/main/compose.yaml
docker compose up -d
```

Then open **<http://localhost:5005/player/>**, or the server's address from
another device on your network. A native install starts with
`python3 run.py`, which opens a setup page once; the
[install guide](docs/INSTALL.md#ways-to-run-it) covers running it as a
background service.

## FAQ

**Do I need a computer switched on all the time?**
The server has to be running while you listen. That can be the computer in
front of you, or an always-on machine such as a NAS, a Raspberry Pi or a VPS.

**Can I listen away from home?**
Yes. The recommended way is [Tailscale](docs/INSTALL.md#4-remote-access-over-tailscale),
a private network between your devices. Do not expose the server directly to
the internet.

**Does it work offline?**
Only in the Android app, for songs you mark **Available offline**. The browser
player and the Windows app need the server. Some
[OpenSubsonic apps](docs/OPENSUBSONIC.md) have offline modes of their own.

**What is the sound quality?**
Music from YouTube has YouTube's lossy quality (Opus or AAC); downloads keep
that stream or convert it to MP3, as set in **Settings → Downloads**. Your own
files play as they are, FLAC included.

**Can I keep my Spotify or Apple Music playlists?**
Yes: request your data export from the service and import it. The export holds
song names, not audio, so Soundsible will look up for each song.
[Import guide](docs/MUSIC_MIGRATION.md)

**Can my family use it?**
Yes. Add accounts in **Settings**; each person has their own library and
history. Adding a second account turns on sign-in.
[Accounts](docs/CONFIGURATION.md#6-accounts-multi-user)

**What leaves my server?**
The requests it needs to work: searches and streams to YouTube, search
suggestions (the text you type) to Google, song and artist lookups to Deezer
and MusicBrainz, lyrics to LRCLIB and lrc.red, podcast searches to Apple, and podcast feeds
and episodes to each show's own host. If you turn on automatic downloader updates,
those come from PyPI. Your listening history and recommendation profile stay on
the server and are never uploaded, unless you connect a
[scrobbling](docs/SCROBBLING.md) service. Live goes through a relay run by the project, or your own,
and can be turned off.
[Privacy](docs/TELEMETRY_PRIVACY.md) · [Settings](docs/CONFIGURATION.md#features)

**Is it legal?**
Soundsible is a tool; what you download and share is your responsibility.
Use music you have the right to use. [Legal & acceptable use](docs/LEGAL.md)

**What if YouTube changes something?**
Downloads rely on [yt-dlp](https://github.com/yt-dlp/yt-dlp), which Soundsible
can keep up to date. On a VPS, YouTube often blocks datacenter addresses:
see [cookies](docs/CONFIGURATION.md#youtube-cookies) and the
[residential relay](docs/VPS_RELAY.md).

**Who makes it?**
[Arzuparreta](https://github.com/Arzuparreta), a musician and software engineer. The
[roadmap](docs/ROADMAP.md) lists what is planned and what is out of scope —
there is no hosted version.

## Documentation

| Set up | Use | Fix and extend |
| --- | --- | --- |
| [Native install](docs/INSTALL.md) | [DJ mode](docs/AUTO_MODE.md) | [Download problems](docs/troubleshooting-yt-dlp-formats.md) |
| [Docker](docs/DOCKER.md) | [Live](docs/LIVE.md) | [Developer documentation](docs/internal/README.md) |
| [Windows app](docs/DESKTOP_BETA.md) | [Import from Spotify / Apple Music](docs/MUSIC_MIGRATION.md) | [Architecture](docs/internal/ARCHITECTURE.md) |
| [Android app](docs/ANDROID_ALPHA.md) | [OpenSubsonic apps](docs/OPENSUBSONIC.md) | [Contributing](CONTRIBUTING.md) |
| | [Scrobbling](docs/SCROBBLING.md) | |
| [Settings & environment](docs/CONFIGURATION.md) | [Privacy](docs/TELEMETRY_PRIVACY.md) | [Security policy](SECURITY.md) |
| [VPS relay](docs/VPS_RELAY.md) | [Roadmap](docs/ROADMAP.md) | [All guides](docs/README.md) |

[Report a problem](https://github.com/Arzuparreta/soundsible/issues) ·
[MIT licence](LICENSE) · [Legal & acceptable use](docs/LEGAL.md)
