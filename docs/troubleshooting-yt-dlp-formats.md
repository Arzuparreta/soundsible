# Download troubleshooting

[Back to guides](README.md)

Soundsible searches and downloads through [yt-dlp](https://github.com/yt-dlp/yt-dlp).
When a download fails, the reason is in the engine's log:

| You run Soundsible with | Read the log with |
| --- | --- |
| `python3 run.py --daemon` | The terminal it runs in |
| systemd | `journalctl -u soundsible -f` |
| Docker | `docker compose logs -f soundsible` |

## How a download is attempted

Each download tries, in order:

1. the native audio stream **without cookies** — public extraction usually
   offers the cleanest audio-only formats. When YouTube cuts the download off
   with HTTP 403, it is tried once more as another anonymous visitor;
2. the same **with your cookies**, if you configured them and YouTube asked
   for sign-in, age confirmation or a cookie-only format, or answered
   "Requested format is not available" or HTTP 403;
3. a **re-encoded** download, with cookies when you have them.

Metadata lookups follow the same order: anonymous first, then `cookies.txt`,
then browser cookies. Cookies are never required for public music; they are a
fallback.

## "Requested format is not available"

Cookies can make YouTube return a different format list, which is why
Soundsible starts without them and retries with them only when needed. If this
error survives all three attempts:

- **Update yt-dlp.** YouTube changes often, and an old yt-dlp is the most
  common cause. On a native install, turn on **Settings → Downloads →
  Auto-update yt-dlp** (admin only) and restart Soundsible: from then on the
  station upgrades yt-dlp before it begins serving, when no other engine is
  using the same Python environment. Downloading the update has a two-minute
  deadline; installation from the downloaded wheels finishes before startup.
  If another engine is using that environment, the update waits until a later
  restart with those engines stopped. Auto-update requires native file locking
  and a writable environment; otherwise it is skipped with a log message.
  During installation, Ctrl+C and normal shutdown wait for pip to finish
  replacing packages. Starting from source after dependencies change also
  requires stopping other engines using that environment.
  The desktop app and Docker ignore the setting: the desktop app ships its own
  yt-dlp with each release, and with Docker you pull the newest image.
- Export a fresh `cookies.txt`; an expired session can fail the same way.

## "Sign in to confirm you're not a bot", empty searches on a VPS

Datacenter addresses are often treated as automated traffic. In order of effort:

1. If you set `SOUNDSIBLE_YT_SEARCH_SOURCE=ytmusic` and searches come back
   empty, remove it to go back to the default, `youtube`.
2. Add YouTube cookies — see [Configuration → YouTube cookies](CONFIGURATION.md#youtube-cookies).
3. Route YouTube through a trusted home computer with the
   [VPS relay](VPS_RELAY.md).

## Downloads stall or time out

Soundsible already forces IPv4 and retries with backoff; the defaults and how
to tune them are in
[Configuration → YouTube and downloads](CONFIGURATION.md#youtube-and-downloads).

The attempt order lives in `download_audio` in
[`shared/downloader/youtube/download.py`](../shared/downloader/youtube/download.py).
