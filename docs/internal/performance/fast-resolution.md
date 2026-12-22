# From a tap to sound, and from a letter to results

Measured and changed on 2026-12-21/22. This records why Soundsible was slow to
start songs, search and draw covers, what was changed, and what is still not
known. To repeat the measurements use
[`scripts/benchmark_station.py`](../../../scripts/benchmark_station.py).

## What a listener waits for now

One engine of each version, started side by side on the same machine, with their
state on the same hard drive, asked in turn for the same things from the real
YouTube and Deezer. Milliseconds. "Busy" means that other programs kept the disk
waiting about 65 % of the time (`/proc/pressure/io`).

| Wait | Before, median | Before, worst | After, median | After, worst |
| --- | ---: | ---: | ---: | ---: |
| New song, first 64 KiB; busy disk | 2,263 | 6,196 | 232 | 522 |
| New song, complete; busy disk | 2,265 | 6,198 | 459 | 825 |
| New song, first 64 KiB; disk in normal use | 2,810 | 5,468 | 170 | 206 |
| New search | 1,089 | 1,287 | 433 | 607 |
| The same search again | 5 | 6 | 7 | 8 |
| Preview covers, six at once | 91 | 138 | 68 | 95 |

- Each row is 12 songs, 8 searches or 15 covers per engine. On the busy disk the
  old engine played only 3 of its 12 songs. YouTube refused one, and it answered
  503 to the other nine while it paused.
- While these ran on the busy disk, the old loop stopped 11 times for 6.6 s in
  all, 1.6 s at worst. The new one did not stop for more than 50 ms.
- A mix of one hour (58 MB) starts in 182 ms and is complete in 7.6 s. It used to
  arrive at 33 KB/s, half an hour in all.
- Covers drawn from originals on the disk gain more. The artwork change was
  measured on its own: 6 new sizes 4,742 to 44 ms, 9 remote images 13,089 to
  229 ms.

In a real browser, from `play()` to the `playing` event on a song the engine had
never seen: Chromium 2,961 before, 270 and 316 after; Firefox 351 after. Seeking
to the middle, back and near the end worked at once, and both browsers reported
the exact duration and fired `ended` at it.

## Why it was slow

Six causes, in the order they cost.

1. **The disk was in the path of every request.** The engine is one gevent loop.
   A SQLite commit or an `fsync` does not yield, so each one stopped the station
   for as long as the disk took. On the reference station, whose volumes are on a
   hard drive, the commit of a song's artwork references alone took 581 ms at the
   median and 1,157 at worst, between the listener's tap and the audio.
   Playback traces, telemetry and the artwork index did the same.
2. **yt-dlp was asked for something it is not built for.** It creates a new client
   for each song: a new TLS connection, the 1.4 MB watch page, three player
   requests in a row and an HLS manifest nobody read. 1.36 s, of which the answer
   needs 0.08 s.
3. **One visitor in four is limited, and it was chosen at random.** YouTube gives
   every anonymous client a `visitor_data` value. With some of them the CDN
   serves the first MiB of a song and answers 403 to the rest. It is a property
   of the value, not of the song or the address: 17 of 68 values completed 0 of
   68 songs, the other 51 completed all of theirs, and none changed while it was
   watched (other samples: 5 of 14, 21 of 112). A station that drew a bad one
   failed, retried and then paused *every* song for 30 seconds.
4. **Nothing was sent until everything was ready.** The song was downloaded whole,
   checked by ffmpeg, rewritten by ffmpeg and only then served. The two ffmpeg
   runs took 170 ms and the player needs none of them to start.
5. **Search waited for its slowest provider.** MusicBrainz only corroborates names
   the others already found, and took 7 s at the median when it answered. Every
   answer waited 2.5 s for it. Results were kept for three minutes, per account,
   in memory. In the app each letter emptied the screen.
6. **Long songs were asked for in one piece.** googlevideo sends a request for up
   to 10 MiB at 13 MB/s and more, and anything larger, an open range included,
   at 33 KB/s. That is every song of more than about eleven minutes.

Covers had the first cause at its worst: 16 new ones took 17.9 s on the hard
drive and 59 ms in memory.

## What was changed

**Asking YouTube** (`shared/downloader/youtube/`)

- `innertube.py` asks the player endpoint directly, over a pooled connection,
  with the client descriptions yt-dlp ships, so upgrading yt-dlp upgrades them.
  yt-dlp stays as the fallback for everything unexpected.
- `visitors.py` keeps three visitors that have already served bytes past the
  first MiB. New ones are tested in the background with the song just played. A
  refusal costs one retry as another visitor, not a pause. Six refusals within a
  minute mean YouTube is refusing the station, and only then does the direct path
  rest for a minute.
- Downloads pass the same visitors to the yt-dlp command. A limited one ended in
  `HTTP Error 403`; a verified one completed the same song.

**Playing** (`shared/media/preview_cache.py`)

- A song is received in memory and served from the first complete fragment. It is
  written to disk once, whole, off the loop.
- It is asked for in parts of 10 MiB, one after the other on one connection. An
  ordinary song is one part.
- A song that cannot be finished ends the player's connection. It used to leave
  it open, short of the length it had promised, and the player waited for good.
- Pausing after refusals is per song (10 s). The whole station pauses only after
  three different songs were refused within a minute.
- `fragmented_mp4.py` does in 1–6 ms what the two ffmpeg runs did, for the one
  container layout YouTube serves. Anything else still goes to ffmpeg. For 16 real
  songs the packets, timestamps, stream facts and decoded samples are identical.
- Apple's players do not start on fragmented files served progressively, so only
  browsers and apps known to read them get the early start. The rest get a
  complete, flat file, 60 ms later in the median song.
- A song is no longer thrown away because ffmpeg was too slow to check it.

**The loop** (`shared/cooperative.py`)

- `write_behind` hands a write nobody waits for to one native thread, in order.
  `off_loop` runs one the caller must see finish on a native thread, and waits.
- Artwork references, artwork files, playback traces, telemetry, cache
  bookkeeping, the kept stream URLs, the download pump's polling and the folding
  of SQLite's logs now use one of the two. Files are read off the loop as well
  (`shared/file_serving.py`).
- One commit in some hundreds still waits for the disk on the loop: the first one
  after a log has been folded syncs the new log's header.

**Search** (`shared/main/catalog/provider_rows.py`, `ui_web/src/main/routes/SearchScreen.ts`)

- What each provider said is kept once for every account, survives a restart, and
  is shown at once while it is refreshed. Rules and lifetimes are in
  [provider pipelines](../discovery/PROVIDER_PIPELINES.md#provider-rows-of-universal-search).
- `stage=quick` answers with the library and kept rows, and asks no provider for
  anything: it is sent for nearly every letter, and a request for each would
  exhaust Deezer's quota before a title is typed. The app shows it first, keeps on screen every earlier result that still matches,
  and replaces rows in place when the complete answer arrives.
- MusicBrainz gets 0.25 s after the others and is left alone after three failures.

**Covers** are described in [Artwork](../ARTWORK.md) and
[the variant quota](artwork-variant-quota.md).

## Decisions

- **No second process.** The study proposed a separate process for media. With
  the disk off the loop the engine did not pause once in the measured runs, so a second process would add deployment and failure modes to fix
  something that no longer happens. Reconsider it if `stalls.jsonl` shows pauses
  that are CPU work.
- **No canary that polls YouTube.** A home station should not contact YouTube
  while nobody uses it. The resolver watches real traffic instead: when half of
  the last 20 songs needed the slow path it writes one warning an hour, and
  `/api/health` shows an administrator the counts under `youtube`.
- **What may be lost in a power cut.** Playback traces, telemetry and artwork the
  engine found by itself can lose about the last 30 seconds. Covers a person
  chose, the library, playlists and accounts are flushed as before.
- **yt-dlp stays.** It knows more clients, reads the operator's cookies and is
  updated when YouTube changes. The direct path is a shortcut, not a replacement.

## Targets

For a station with its state on a hard drive, at the 95th percentile:

| What | Target | Measured, busy disk |
| --- | ---: | ---: |
| From tap to the bytes a player starts on | 800 ms | 339 ms |
| First result of a search: library and kept rows, after the last letter | 100 ms | 89 ms (80 of them waiting for another letter) |
| Complete new search, after the last letter | 1,000 ms | 957 ms (350 of them waiting for another letter) |
| Longest pause of the loop | 50 ms | none above it |

The samples are small, so read the measured column as "about this", not as a
guarantee. `scripts/benchmark_station.py` repeats it.

## Not known

- **Real iPhones and Safari.** They get the complete flat file, which is the kind
  of file they already got, but no Apple device has played one of these.
- **Android.** ExoPlayer is documented to read fragmented MP4 and receives it.
  The fixture suite runs in CI; no phone was measured.
- **The reference station itself.** These numbers come from isolated engines on
  its machine and disk, not from the station in use.
- **How long a visitor stays good.** None changed in the hour they were watched,
  which is why they are kept for one hour.
- **Without a JavaScript runtime** the image's yt-dlp skips the clients that need
  one. The fallback resolves songs today without them. If YouTube closes the
  clients it uses, the image will need one.
- **Disk detection.** `detect_rotational_disk` answers "ssd" when the volume's
  device is not listed in `/proc/partitions`. Correcting it would lower download
  concurrency from three to one on such stations, which is a decision of its own.
