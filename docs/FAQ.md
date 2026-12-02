# Frequently asked questions

[Back to guides](README.md)

## Running Soundsible

### Do I need a computer switched on all the time?

The server has to be running while you listen. That can be the computer in front of you, or an always-on machine such as a NAS, a Raspberry Pi, or a VPS.

### Can I listen away from home?

Yes. The recommended way is [Tailscale](INSTALL.md#4-remote-access-over-tailscale), a private network between your devices. Do not expose the server directly to the internet.

### Does it work offline?

Only in the [Android app](ANDROID_ALPHA.md), for songs you mark **Available offline**. The browser player and the Windows app need the server. Some [OpenSubsonic apps](OPENSUBSONIC.md) have offline modes of their own.

## Music, quality & imports

### What is the sound quality?

Music from YouTube has YouTube's lossy quality (Opus or AAC); downloads keep that stream or convert it to MP3, as set in **Settings → Downloads**. Your own local files play as they are, FLAC included.

### Can I keep my Spotify or Apple Music playlists?

Yes. Request your data export from the service and import it into Soundsible. Because the export holds song names rather than audio files, Soundsible looks up each song for you. See the [Import guide](MUSIC_MIGRATION.md).

### What if YouTube changes something?

Downloads rely on [yt-dlp](https://github.com/yt-dlp/yt-dlp), which Soundsible can keep up to date automatically. On a VPS, YouTube often blocks datacenter IP addresses: see [YouTube cookies](CONFIGURATION.md#youtube-cookies) and the [residential VPS relay](VPS_RELAY.md).

## Accounts, privacy & legal

### Can my family use it?

Yes. Add accounts in **Settings**; each person gets their own library, playlists, queue, and listening history while downloaded audio files are shared so nothing downloads twice. Adding a second account turns on sign-in. See [Accounts](CONFIGURATION.md#6-accounts-multi-user).

### What leaves my server?

Only the requests Soundsible needs to work:

- Searches and streams to YouTube
- Search suggestions (the text you type) to Google
- Song and artist metadata lookups to Deezer and MusicBrainz
- Synced and plain lyrics to LRCLIB and lrc.red
- Podcast searches to Apple, and podcast feeds and episodes to each show's host
- Automatic `yt-dlp` updates from PyPI (only when enabled)

Your listening history and recommendation profile stay on your server and are never uploaded unless you connect an optional [scrobbling](SCROBBLING.md) service. [Live](LIVE.md) rooms go through a relay run by the project (or your own) and are off until you start one. See [Privacy](TELEMETRY_PRIVACY.md) and [Feature settings](CONFIGURATION.md#features).

### Is it legal?

Soundsible is a tool; what you download and share is your responsibility. Use music you have the right to use. See [Legal & acceptable use](LEGAL.md).

### Who makes it?

[Arzuparreta](https://github.com/Arzuparreta), a musician and software engineer. The [Roadmap](ROADMAP.md) lists what is planned and what is out of scope — there is no hosted version.
