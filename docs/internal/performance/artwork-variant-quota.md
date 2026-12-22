# Artwork variant disk quota

Generated JPEG sizes/crops now share a 512 MiB quota per artwork cache directory.
`SOUNDSIBLE_ARTWORK_CACHE_MB` overrides it with a nonnegative integer in MiB,
read when the store is constructed. Restart the engine after changing it.
`0` disables retention; negative/invalid values log a warning and use 512 MiB.
Original images, references and their public revision tokens are never evicted.

## Admission and lifetime

Reading a variant takes no lock and does not open the index. Writing is
bookkeeping nobody waits for: a drawn picture is answered from memory and handed
to `write_behind`, which admits everything that is waiting in one commit. Until
then (longer when the disk is slow, up to 32 MiB) other requests are answered
from the same bytes. Past that, pictures are sent and not retained.

A separate `variants.sqlite3` records filenames, sizes and recent use; its
indexed ordering and byte counter avoid directory scans. Use is remembered in
memory and recorded for all variants together, at most once a minute or with
the next admission, without touching JPEG mtime. There is no resident collection
of indexed filenames in Python. SQLite page caches have 512 KiB targets.

If admitting an image would exceed the quota, oldest usage records are evicted
in indexed pages of 100 until old bytes plus the new image fit within 90% of the
quota. An image larger than that target but within the quota may occupy the
cache alone. An image larger than the quota is served without retention.

Directory reconciliation runs with the first bookkeeping of each store instance,
after a failure, or when an earlier version left its persistent dirty flag.
It checks the index's integrity, uses `scandir` and a disk-backed temporary
SQLite membership table, retains known usage timestamps and imports legacy
files with mtime as initial usage. Missing and empty files leave the index;
recognized orphan variants enter it. Known publication staging leftovers are
removed under the same coordination lock. Missing/corrupt indexes are rebuilt;
arbitrary files and symlinks are not cleaned. Overlapping cache/original
directories disable retention and cleanup. No request waits for it.

A directory lock (`flock` on Unix, one-byte `msvcrt.locking` on Windows) coordinates
admission and unlink across processes. The writer waits five seconds for another
process, then leaves its pictures unretained. Processes may still encode the
same cold image concurrently, but admission rechecks the winner and never
charges or publishes the variant twice. Two processes with different quotas each
enforce their own when they write.

HTTP answers from an already-open descriptor or from the bytes just drawn. It
explicitly supplies JPEG MIME, length, last-modified time and a filename-derived
ETag; ranges, HEAD, conditional 304, revision redirects and cache policy remain.
Descriptors close on normal completion, 304/HEAD, exceptions and cancellation.

On Unix an unlinked file remains readable through an open descriptor. On Windows
an unlink denied because of an open reader is skipped.

## No wait for the disk

Nothing here is flushed: no `fsync`, and SQLite with `synchronous=OFF`. The
rollback journal keeps a killed process harmless. The order of writes does the
rest: files are removed before the commit that forgets them and published after
the commit that counts them, so an interruption leaves at most a record without
a file, never a file nobody counts. One commit admits any number of pictures.

A power cut can leave a variant empty or cut short. Each is read in full before
its first use in a process and at most once a minute after; one that does not
start and end like a JPEG is drawn again. A damaged index is found by the
integrity check at start, or by SQLite later, and built again from the directory.

## What the quota counts

The limit counts retained generated JPEG bytes, not originals, index files,
SQLite journals, lock files, temporary publication files or deleted files still
held open by clients. Those can temporarily require extra disk. A picture that
is not retained stays in memory only while it is being sent. Pillow must still
decode images in memory; this is not a zero-memory image pipeline.

Existing undeletable files can keep a legacy cache over quota until the operating system
allows deletion; subsequent accesses retry cleanup and new admissions cannot
increase that overage. There is no background cleaner, whole-directory scan on
each hit, or vacuum inside HTTP requests. SQLite reuses freed index pages.

## What not waiting is worth

Measured on 2026-12-22 against the version before it, alternating the two in a
gevent process on one busy 7200 rpm drive (three rounds) and on tmpfs (three
rounds). The remote pictures come from a local server with 40 ms of latency.
Values are medians of the rounds; stall is the longest time the loop did not run.

| Work | Disk | Before | After | Stall before | Stall after |
| --- | --- | ---: | ---: | ---: | ---: |
| 6 new covers | drive | 4,742 ms | 44 ms | 1,521 ms | 1 ms |
| 9 new remote pictures | drive | 13,089 ms | 229 ms | 1,334 ms | 2 ms |
| 6 new originals | drive | 1,889 ms | 293 ms | 417 ms | 1 ms |
| 8 resolutions observed | drive | 2,238 ms | 2 ms | 2,237 ms | 1 ms |
| 16 new covers | tmpfs | 414 ms | 208 ms | 11 ms | 5 ms |
| 24 new remote pictures | tmpfs | 1,065 ms | 621 ms | 46 ms | 9 ms |

The image child holds 32 to 36 MB between jobs with four lanes, and reached
448 MB with six 36-megapixel pictures waiting at once. With 10,000 retained
variants, the first cover after a start took 2 ms while reconciliation ran
behind it.

## Validation of the first version (2026-11)

The full Python suite passed 1,429 tests. Final focused quota tests passed 25,
including three additional index-failure/interrupted-publication/path-safety
cases. `npm test` passed type checking and 1,123 client tests. Ruff and
`git diff --check` passed.

Coverage includes LRU/size limits, zero/oversized admission, invalid configuration,
original preservation and unchanged public revisions, missing/corrupt indexes,
legacy adoption, crash reconciliation, missing files, symlinks/unknown paths,
no hot-path scan or regeneration, amortized usage writes, threaded and three-
process admission, active-reader eviction, temporary fallback and descriptor
closure. HTTP tests cover JPEG bytes/length, ETag/304, HEAD, byte ranges, invalid
ranges and client cancellation, with retained and temporary variants.

Tests ran on Linux. Windows open-file deletion denial is simulated, but native
Windows locking/HTTP behavior has **not been validated** in this environment.

## Measurement of the first version

```sh
venv/bin/python scripts/benchmark_artwork_variants.py --counts 1000 10000
```

The script uses an on-storage temporary directory beside the repository, real
JPEG fixtures and real decoding for a new 640px variant. A deliberately small
quota forces adoption/eviction of about half the legacy variants. Warm times
are medians of 30 uninstrumented accesses; memory is measured separately with
tracemalloc. Reconciliation time includes tracemalloc overhead. Fixtures are
excluded from Python peaks, as are native SQLite/Pillow allocations. These are
local cache costs, not full HTTP latency, total RSS or audio-performance claims.

Recorded locally after the test suites completed; [raw results](artwork-variant-quota-results.jsonl).
Byte values are exact; timing is milliseconds.

| Legacy variants | JPEG limit | Retained JPEGs | Index bytes | Warm median ms | Extra warm Python bytes | Instrumented reconciliation ms |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1,000 | 25,556,511 | 23,266,522 | 364,544 | 0.181 | 267,381 | 590.158 |
| 10,000 | 255,071,004 | 229,829,498 | 3,514,368 | 0.181 | 267,381 | 5085.273 |

Reconciliation peak Python allocations were about 1.31 MB / 1.28 MB, respectively.
Generating the new 640px variant took 218 / 260 ms, including disk admission.
These figures do not compare against the previous unbounded-cache implementation.
They demonstrate quota enforcement, bounded scratch allocation and hot-path cost;
they are not a claim that adding quota bookkeeping makes cache hits faster.
