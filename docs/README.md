# Soundsible documentation

[Back to Soundsible](../README.md)

## Get started

| Guide | What it covers |
| --- | --- |
| [Docker](DOCKER.md) | Recommended server setup with Compose, mounting an existing music directory, backups, and updates. |
| [Install & deployment](INSTALL.md) | Native installation from source, running as a `systemd` service, Tailscale remote access, storage, and reverse proxies. |
| [Windows desktop app (beta)](DESKTOP_BETA.md) | Windows 11 installer, local server vs. remote client connection modes, and why there is no Linux desktop app. |
| [Bring your music](MUSIC_MIGRATION.md) | Import playlists and saved songs from Spotify and Apple Music exports. |
| [FAQ](FAQ.md) | Common questions on hosting, offline playback, sound quality, privacy, and legality. |

## Apps & devices

| Guide | What it covers |
| --- | --- |
| [Devices & remote control](DEVICES.md) | Supported platforms and status, controlling another Soundsible device, and moving playback between devices. |
| [Android app (alpha)](ANDROID_ALPHA.md) | Install the APK, pair with your server, offline copies, Android Auto, and current limits. |
| [iOS status](IOS.md) | Build and installation notes — native iOS behaviour is still unverified on real hardware. |
| [OpenSubsonic](OPENSUBSONIC.md) | Connect third-party music apps to your saved Soundsible library. |
| [Car integration](CAR_INTEGRATION.md) | Browser Media Session controls, Bluetooth metadata, and native car integration status. |

## Standout features

| Guide | What it covers |
| --- | --- |
| [Auto DJ mode](AUTO_MODE.md) | Start an automatic beat-matched set, pick influences, request songs, and edit transitions. |
| [Live rooms](LIVE.md) | Broadcast what you are playing to a public web room, relay setup, and browser requirements. |
| [Scrobbling](SCROBBLING.md) | Report plays from every connected device to ListenBrainz, Last.fm, or Maloja. |
| [Podcasts](PODCASTS.md) | Country charts, subscriptions, and episode playback. |
| [Agent API](AGENT_INTEGRATION.md) | Control a running Soundsible engine from local assistants and automation agents. |

## Operate, privacy & fixes

| Guide | What it covers |
| --- | --- |
| [Configuration & sources](CONFIGURATION.md) | Settings, environment variables, multi-user accounts, downloads, YouTube cookies, and file locations. |
| [VPS YouTube relay](VPS_RELAY.md) | Keep Soundsible on a VPS while routing YouTube lookups through a trusted home machine over Tailscale. |
| [Download troubleshooting](troubleshooting-yt-dlp-formats.md) | Diagnosing `yt-dlp` extraction, format, and cookie issues. |
| [Privacy & local telemetry](TELEMETRY_PRIVACY.md) | What listening data stays on your server and how to turn recommendation learning off. |
| [Legal & acceptable use](LEGAL.md) | Responsibilities when downloading and sharing audio. |
| [Roadmap](ROADMAP.md) | Current capabilities, priorities, and what is intentionally out of scope. |

## Contributing

Internal design notes, architecture contracts, handoffs, and audits live in [`internal/`](internal/README.md). Start with [Contributing](../CONTRIBUTING.md) and the [security policy](../SECURITY.md).

## Built with

FFmpeg runs on the host; Python dependencies come from `pip`, and the web player is built with `npm` in `ui_web/`.

| Project | License | Role |
| --- | --- | --- |
| [SolidJS](https://www.solidjs.com/) + [Vite](https://vite.dev/) | MIT | Web player (`ui_web/`) |
| [Flask](https://flask.palletsprojects.com/) + [Socket.IO](https://socket.io/) | BSD / MIT | Station Engine API and real-time events |
| [yt-dlp](https://github.com/yt-dlp/yt-dlp) | Unlicense | YouTube and YouTube Music search and downloads |
| [LRCLIB](https://lrclib.net/) & [lrc.red](https://lrc.red/) | Public APIs | Synced and plain lyrics |
| [Deezer](https://developers.deezer.com/) & [MusicBrainz](https://musicbrainz.org/) | Public APIs | Discovery metadata and recording identification |
| [ListenBrainz](https://listenbrainz.org/), [Last.fm](https://www.last.fm/api) & [Maloja](https://github.com/krateng/maloja) | Public APIs | Optional per-account [scrobbling](SCROBBLING.md) |
| [FFmpeg](https://ffmpeg.org/) | LGPL / GPL | Audio conversion and probing |
