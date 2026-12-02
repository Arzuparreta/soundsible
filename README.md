<h1><img src="branding/logo-app-rounded.png" alt="" width="34" align="absmiddle">&nbsp; Soundsible</h1>

[![License: MIT](https://img.shields.io/badge/license-MIT-blue?style=flat-square)](LICENSE) [![Release](https://img.shields.io/github/v/release/Arzuparreta/soundsible?style=flat-square)](https://github.com/Arzuparreta/soundsible/releases) [![Docker](https://img.shields.io/badge/docker-amd64%20%C2%B7%20arm64-2496ED?style=flat-square)](docs/DOCKER.md)

A free, self-hosted music experience with everything baked into a single service. Stream or download from YouTube and YouTube Music, with on-server discovery and automatic beat-matched DJ sets — no subscription and no account on any third-party service.

**Learn more in the [documentation](docs/README.md) · [FAQ](docs/FAQ.md) · [Website](https://arzuparreta.github.io/soundsible.github.io)**

<picture><source media="(prefers-color-scheme: light)" srcset="docs/images/demo-light.gif"><img src="docs/images/demo-dark.gif" alt="Soundsible demo showing search and instant playback, endless autoplay queue, synced lyrics, Auto DJ mode, and the mobile interface" width="100%"></picture>

<sub>The music shown is CC BY from Jamendo: [credits](ui_web/showcase/CREDITS.md).</sub>

## How it works

<picture><source media="(prefers-color-scheme: light)" srcset="docs/images/how-it-works-light.svg"><img src="docs/images/how-it-works-dark.svg" alt="Sources (YouTube, YT Music, podcasts, or local files) flow into your self-hosted Soundsible server and out to your devices (Browser/PWA, Windows app, Android app, or OpenSubsonic clients)" width="100%"></picture>

## Get started

**Docker** (recommended — Linux, macOS, NAS, Raspberry Pi):

```bash
curl -O https://raw.githubusercontent.com/Arzuparreta/soundsible/main/compose.yaml
docker compose up -d
```

Then open **<http://localhost:5005/player/>** (or your server's address from any phone or browser on your network).

**From source** (Python 3.11+, Node.js, FFmpeg):

```bash
git clone https://github.com/Arzuparreta/soundsible.git && cd soundsible
cd ui_web && npm ci && cd ..
python3 run.py
```

**Windows 11 desktop app** (beta): download the installer from [Releases](https://github.com/Arzuparreta/soundsible/releases) — runs the server locally or connects to one you already run ([details](docs/DESKTOP_BETA.md)).

More setup options: [`systemd` service](docs/INSTALL.md#run-it-as-a-systemd-service) · [existing music directory](docs/DOCKER.md#use-an-existing-host-library) · [Tailscale remote access](docs/INSTALL.md#4-remote-access-over-tailscale) · [VPS relay](docs/VPS_RELAY.md) · full [Docker](docs/DOCKER.md) and [native install](docs/INSTALL.md) guides.

## Beyond a music player

| | |
| --- | --- |
| **Auto DJ (beta)** | Measures each song's tempo, beat grid, and key to mix a continuous set across two decks. [DJ guide](docs/AUTO_MODE.md) |
| **Bring your library** | Import Spotify or Apple Music exports, or point at an existing local music directory (FLAC included). [Import guide](docs/MUSIC_MIGRATION.md) |
| **Devices & Live rooms** | Control playback across your devices, listen offline on Android (alpha), or broadcast a public room without accounts. [Devices](docs/DEVICES.md) · [Live](docs/LIVE.md) |
| **On-server discovery** | Endless Autoplay and Radio learn strictly on your server, per account, with optional [scrobbling](docs/SCROBBLING.md). |

## Your data & privacy

Your library, accounts, playlists, listening history, and recommendation profile stay on your server. Soundsible only makes the external requests needed to work (YouTube for search and audio, LRCLIB and lrc.red for lyrics, Deezer and MusicBrainz for metadata, and Apple for podcast search); scrobbling and Live rooms stay off until you enable them. See [Privacy](docs/TELEMETRY_PRIVACY.md) and [Legal & acceptable use](docs/LEGAL.md).

## Feedback & contributing

Found a bug or want to help (including testing the unverified [iOS port](docs/IOS.md))? Open a [GitHub issue](https://github.com/Arzuparreta/soundsible/issues), browse the [FAQ](docs/FAQ.md) and [Roadmap](docs/ROADMAP.md), or read [Contributing](CONTRIBUTING.md) and our [security policy](SECURITY.md).
