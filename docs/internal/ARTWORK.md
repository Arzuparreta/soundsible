# Artwork storage and delivery

Soundsible keeps the best available artwork outside the audio file. Audio
repair can still shrink embedded pictures without reducing UI quality.
Original bytes are stored once by SHA-256 under `data_dir/artwork/objects`;
`data_dir/artwork/index.sqlite3` holds references, dimensions, provenance,
revisions, account overrides, source observations and recovery progress. Back up and restore the **whole artwork
directory**, alongside the library and `config_dir/.artwork-selection-key`. The documented Docker data-volume backup
already includes it. Stop the service during a filesystem backup.

The index uses a write-ahead log, so a reader never waits for a commit. The
engine keeps one connection open for as long as it runs: closing the last one
flushes the log. A clean stop folds the log into the index; after a kill,
`index.sqlite3-wal` holds the newest commits and belongs with it. Earlier
versions open the file as it is.

What a power cut can take:

| Data | Written | After a power cut |
| --- | --- | --- |
| Originals | flushed before the index names them | kept |
| A cover set or removed by hand, an album image chosen with a download, their move to a new track id | flushed before the request is answered (`connect(durable=True)`) | kept |
| References the engine found itself, recovery progress, provider pauses | in the log, unflushed | the last half minute may be missing, and is worked out again |
| What a resolution said about a video's pictures | `write_behind`, after the audio is on its way | the same |
| Variants and their index | `write_behind`, never flushed | drawn again |

The process being killed loses nothing in the first three rows.

Variants live under `cache_dir/artwork` and can be deleted while the service is
stopped. Originals cannot be reconstructed from these smaller images. Retired
originals are retained, including after a track changes identity; there is no
automatic destructive garbage collection in this change.

## Existing libraries

An automatic background worker starts after API startup. It preserves local
embedded artwork and matching larger legacy cache images first. For tracks
marked as YouTube artwork, it checks that video's higher-resolution image,
accepting only a larger image with compatible proportions and a conservative
perceptual match. It does not search by title or substitute official album art.
Manual, removed and unknown-source artwork never triggers external recovery.
A manual edit wins over an in-flight recovery result.

Recovery is resumable: one worker, at most one external request per second,
bounded retry windows with exponential backoff, and persisted provider `Retry-After` support.
Failures and unavailable improvements are recorded with reevaluation deadlines rather than retried on every boot. New material source evidence can reopen evaluation. If a better source is unavailable, the existing image remains.
A perceptual match is a conservative heuristic, not proof of image identity.
Diagnostics in the index distinguish preservation, improvement and failures;
debug logs report state totals, stored bytes and elapsed time. The worker does
not download remote audio and image HTTP requests never query providers.

## HTTP contract

`GET /api/static/cover/<track_id>` retains the original-image behavior and
returns the actual MIME type. `size=thumb` remains compatible. New `size` values
are `160`, `320`, `640`, `960`, and `1280`; `fit` is `original` (default) or
`square`. Square variants crop before resizing. No variant enlarges the source.
JPEG variants use quality 90 and normalized orientation.

Library responses add optional `artwork_revision`, `artwork_width` and
`artwork_height` and account-specific `artwork_scope`. The UI uses these to build `srcset` with the actual available
square resolution. `rev` identifies the artwork revision; current revision
responses are privately cacheable for a year with `ETag`. A stale revision
redirects to the current one without immutable caching. Unversioned requests and placeholders revalidate privately, including after an account change. A temporary processing failure returns 503 with `no-store` and `Retry-After`, rather rather than caching an absent cover. Original content is deduplicated; variants
are generated once per content hash, size, crop and transform revision, by a
lazy child process outside the cooperative HTTP hub. The same child validates
new master images. CLI tools without gevent retain local processing.

`GET /api/v1/media/image/<id>` draws a remote picture the engine signed
(`shared/main/podcasts/artwork.py`). Its URL can only ever name one picture, so
the answer is `private, immutable` for the 30 days the engine keeps it. The
first request fetches the picture once and draws the 1280 px master and the
size asked for from one decode; a size larger than the picture is the master
itself.

## Where the work runs

Nothing in a cover request waits for the disk on the loop that serves every
other request (`shared/media/artwork_flow.py`):

- A variant drawn or read in the last minute is opened on the loop: two system
  calls, no index, no thread. Reference lookups are answered from memory for as
  long as SQLite's `data_version` says nobody has committed.
- Everything else that touches the disk is one hop to a native thread. A
  variant is read in full there, which checks it and leaves it in memory for
  sending.
- A request that finds the lanes busy waits for its turn within its deadline.
  Interactive work goes before recovery. Requests for the same picture share
  one download and one drawing, and share a failure that is about the picture;
  a deadline or cancellation is only its own caller's.

| Lane | At once |
| --- | --- |
| Drawing and validating | half the cores, one to four |
| Remote pictures for a screen | 6, and 4 per host |
| Public originals for recovery | 4, and 2 per host |

A host that answers 429 or 503 is left alone for its `Retry-After`: in memory,
for at most an hour, for screens; in the index for recovery, which also keeps
404s for 30 days.

Artwork in fixed-size rows and larger slots uses the same image renderer.
Rows offer square 160 and 320 px variants for library thumbnails and use the
largest row token (60 CSS px) as the density hint. Grids reuse the column width
the collection already knows. Other large surfaces measure their slot.
Virtualized collections admit new artwork when its row intersects the
scrollport. Overscan keeps the layout ready for scrolling. New loads start
at a limited rate during a fling and the destination drains once movement
pauses. Once attached, the source stays with its slot until the artwork changes.
The browser manages the cache and decodes collection artwork asynchronously.
External catalog pictures keep provider-supplied URLs. A catalog acquisition
can preserve the explicitly chosen album image after server verification and
an account-bound authenticated receipt. Audio publication does not wait for it;
the recovery worker processes that durable choice. User-edited and removed
covers belong to that account, shadowing the shared source. Ambiguous legacy
global manual refs are preserved. No arbitrary URL proxy is introduced.
Personal rekeys copy only that account's choices; pending receipts are checked
against the incoming track's current video. The durable queue job is completed
only after its optional artwork intent is recorded, including crash replay.

Public image downloads for recovery use a separate lazy child and a pooled
session without ambient credentials or proxies. Each child runs its jobs on
threads, because Pillow releases the GIL while it decodes, resizes and encodes:
several cores for the memory of one interpreter. Pictures over four megapixels
still decode one at a time. Pictures travel through the pipes, not through
temporary files. The parent supervises each entire operation, including DNS and
response headers. A thread cannot be killed, so a child with a job past its
deadline takes no new work and is killed once the jobs beside it have finished,
at once when there are none. When a child dies, the jobs it carried are tried
once more, each in a child of its own, so one bad picture cannot fail the rest
of a page. There can be two image-related interpreters; both retire when idle.

YouTube search uses declared thumbnail candidates already present in extractor
responses. Resolution retains public source observations; the existing preview
status response can carry a better same-video primary thumbnail. Failed optional
upgrades retain their previous image. Guessed dimensionless extractor URLs and
alternative video frames do not outrank known primary references.
Small preview rows retain their original thumbnail rather than requesting the
large upgrade. Large CSS surfaces layer the preceding image under an upgrade.

See [architecture and validation](audits/2026-11-07-artwork-requests.md) for
resource ownership, cancellation, recovery and remaining platform limits.

## Historical local validation sample

A 100-image sample from the existing local cache averaged 289.9 KiB per
original. Square JPEG variants averaged 8.2 KiB at 160 px, 25.9 KiB at 320 px,
56.0 KiB at 640 px and 65.3 KiB at 960/1280 px (those last sizes converge because
sources are not enlarged). Mean local generation time was 7.89 ms per variant;
a warm variant lookup was 0.019 ms. These are filesystem measurements on the
development machine, not HTTP latency or a guarantee for another library.
