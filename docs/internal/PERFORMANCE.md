# Resource usage and performance validation

Soundsible can run its server and installed web client on the same machine as a
GPU-bound game. Diagnose those processes separately: low aggregate CPU usage
neither rules out an expensive rendering thread nor proves that audio decoding
is responsible for stutters.

## Findings and limits

Measurements on 2026-09-11/12 used a Ryzen 5800X, RTX 3060, 32 GiB RAM and
FirefoxPWA under X11/i3. The resumed comparisons ran **without Arma Reforger**,
with a 1760 × 990 CSS-pixel client viewport. CPU percentages below refer to one
logical CPU; 100% is not the whole 16-thread machine. Client numbers sum the
browser process tree. Server numbers include its descendants.

The following are controlled changes to wallpaper animation timing in the same
client, with the same track reset before each sample. They are not a comparison
between two complete application releases.

| Scenario | Existing continuous drift | Drift at 10 updates/second |
| --- | ---: | ---: |
| NORMAL playing, three alternating 40-second samples per variant | 48.46–49.62% CPU | 19.43–19.77% CPU |
| DJ view playing, one 30-second sample per variant | 46.23% CPU | 19.80% CPU |
| Full player paused, one 30-second sample per variant | 44.98% CPU | 6.27% CPU |
| Whole GPU board power in the paused comparison | 38.77 W | 21.78 W |

Final acceptance repeated NORMAL with three alternating **60-second** samples
per variant on the completed implementation. Reference client CPU was 48.25,
48.35 and 48.78%; updated CPU was 19.03, 19.07 and 19.65% (about 60% lower).
Server CPU ranged from 0.75 to 1.42% across these runs. Whole-board power was
38.91–39.61 W in the reference samples and 31.92–33.43 W in the updated samples.
The playing comparison saves less board power than the paused control above;
remaining animated playback UI still generates graphical work. Both comparisons
use the same 1760 × 990 viewport. Playback remained active and the temporary
animation overrides were restored afterward.

During stable playback, the server used approximately 0.7–1.3% of one CPU.
The collapsed client used 0.07% while paused and 11.80% while playing in separate
30-second samples. A frozen-wallpaper, paused control used 0.73%; freezing a
visible wallpaper is a diagnostic control, **not product behavior**.

GPU clocks changed substantially with the workload. Per-process `nvidia-smi`
utilization did not show a consistent proportional improvement: it is not a
measure of additive shares of total GPU capacity. The power figures describe
the whole board, including other applications. Client PSS was approximately
722–739 MiB across the alternating samples; no sustained client-memory
improvement was established.

Browser-induced page hiding used Firefox's browsing-context activation, which
produced a real `visibilitychange` event and `document.hidden === true`. Client
CPU averaged 2.82% over 30 seconds. The displayed position remained at 20 seconds
while hidden and caught up to 73 seconds on returning, with playback still
active. This validates page-lifecycle behavior, not physical audibility or the
window manager's occlusion detection. In this i3 setup, moving the PWA to another
workspace could leave its page reported as visible. Losing focus must never be
used as a substitute for hiding.

Early exploratory automation changed recommended preferences in the original
browser profile. Later comparisons used a separate copied profile with automatic
recommended-preference changes disabled. Do not treat the early exploration as
an untouched-profile baseline. Raw browser profiles and account-local traces
are not repository artifacts.

The reported game drop from roughly 90 to 40 FPS was not reproduced with a
controlled frame-time recording. Earlier HUD snapshots varied with the game
scene and server conditions. These results establish lower Soundsible resource
usage; they do **not** establish a particular FPS recovery or allocate a
percentage of game stutters to either client or server.

### Chromium: the open stage on a modest GPU

Measurements on 2026-10-14 targeted dual-core laptops with integrated graphics
running the Chrome PWA. Playwright's Chromium ran on the same Ryzen 5800X at a
1366 × 768 viewport, once on the RTX 3060 (ANGLE over Vulkan) and once on
SwiftShader as the stand-in for a browser without GPU acceleration. CPU is the
whole browser process tree from `/proc`, as a share of one logical CPU; frame
rate counts viz `DrawFrame` events. The two builds were served side by side and
alternated in the same session; figures are medians of four alternating
samples per build on each.

| State | GPU before | GPU after | Frames/s | SwiftShader before | SwiftShader after |
| --- | ---: | ---: | ---: | ---: | ---: |
| Library, playing | 5.2% | 3.2% | 60 → 11 | 4.8% | 3.5% |
| Full player, playing | 29.1% | 13.4% | 60 → 20 | 103% | 99% |
| Full player, paused | 10.2% | 5.2% | 10 → 2 | 64% | 15% |

Every frame in which anything on the stage changes makes the compositor redo
each backdrop-filtered surface above the wallpaper, so the cost followed the
frame rate of the smallest moving things. Largest first, while playing: the
queue's three-bar equaliser repainting the queue tile at 60 fps, a second blur
on every stage panel over a wallpaper already blurred by 62px, the 10 Hz
wallpaper steps, and the mini-player's progress rail, whose transition
repainted the page under it eight times a second. The equaliser now steps at
about 17 fps with all bars changing on the same frame, the glass only
saturates, the wallpaper steps twice a second, and the rail stays on its own
layer and moves in two steps per update.

Screenshots of both builds with the same frozen frame differ by a CIE76 ΔE
under 2.3 (the usual just-noticeable difference) on at least 99.9% of the pixels
in the dark, light, slate and forest-green themes, with a maximum of 3.3;
pure black, which has no glass, is identical.

The blurs nested inside the panels (the browser's top bar, the queue's section
heads) stay. Dropping them saved about one more point in Chromium, but on the
mobile layout Playwright's WebKit, which composites in software, then never
settled: elements in the panels stayed "not stable" for 30 seconds and scroll
restoration was lost, on CI and locally on two CPUs. WebKit is the iPhone's
engine, so they stay until that is understood.

With SwiftShader, the playing player stays bound by the wallpaper's own 62px
blur, which is recomputed on every frame anything changes above it: removing
that filter alone took the GPU process from 92% to 17% at the same frame rate.
On a hardware GPU the same filter made no measurable difference. A pre-blurred
wallpaper image is therefore the next step only for browsers that composite in
software; check `chrome://gpu` before pursuing it.

## Work by subsystem

| Subsystem | Work and policy |
| --- | --- |
| Player wallpaper and translucent panels | The slow full-viewport background causes repeated composition. Retain the artwork, blur, scale and crossfade; quantize only its 38-second pan into 76 steps. The panels' glass over the wallpaper saturates but does not blur it again. |
| Small animations on the stage | Anything that moves inside or under the glass costs a composite of the whole stage per frame. Budget such animations in frames: the queue equaliser steps every 60 ms, with delays that are multiples of the step so all bars change on the same frame. |
| Mini-player progress rail | Composited transform on a layer of its own (`will-change`), two steps per timeupdate. |
| Hidden-page presentation | Pause decorative CSS animation and unsubscribe progress/lyric presentation from the clock. Catch up immediately on visibility restoration. |
| Audio and DJ transport | Keep media clocks, hidden-page handoffs, recovery, Media Session and device synchronization independent of presentation visibility. |
| Playback diagnostics | Track pending serialized size incrementally rather than serializing the accumulated batch on every event. Preserve ordering, bounded storage, retries and account isolation. |
| DJ analysis | Calculate spectral features in batches of at most 256 frames. Carry adjacent-frame flux across batch boundaries and retain the mean spectrum. Avoid BLAS worker teams for small reductions. The rhythm pass is one more bounded float32 STFT; its bands and pitch classes are summed with `np.add.reduceat`, not a matrix product, and attacks are measured per beat window without a full-length copy of the signal. |
| Cooperative server scheduling | The daemon patches threading with gevent. Offload pure numerical composition to its native thread pool; keep subprocess and SQLite ownership unchanged and retain two concurrent analysis jobs. Plain unpatched processes run directly. |
| Preview streaming and prefetch | Shared transfers, bounded queues, cancellation and foreground priority prevent redundant competing downloads. Songs are resolved directly and served from their first fragment; see [fast resolution](performance/fast-resolution.md). |
| Disk work of the engine | Commits, flushes and file reads leave the loop through `write_behind` and `off_loop`. `scripts/benchmark_station.py serve` records every pause above 50 ms with its cause. |
| Artwork, loudness and background jobs | Existing bounded artwork generation, cached measurements and disk-aware worker limits remain in place. No blanket resource caps or quality reductions are introduced. |

Rasterizing the wallpaper into a canvas did not reduce sustained cost in repeated
native-browser comparisons and was discarded. In Firefox, pausing small
equalizer bars or forcing their composition produced little benefit; in
Chromium the same bars were the largest cost of the open player (see above).
Explicitly hiding the already-covered mini-player did not reduce cost either.
These experiments do not justify additional product complexity.

## Server benchmarks

The reference is commit `f597171`; comparison processes execute its trusted
`shared/main/listening/dj_engine.py` directly against the same installed dependencies and current
shared helpers; this isolates the analysis change rather than checking out a
second complete server. Fresh processes prevent allocator high-water
marks from leaking between runs. Synthetic PCM and temporary WAVs do not touch
the station library or caches. Numeric equivalence is checked recursively with
`rtol=atol=1e-10`; strings, keys and list lengths must agree.

Three-run medians for feature extraction, excluding FFmpeg and provider traffic:

| Synthetic audio | Reference wall time | Updated wall time | Reference peak RSS | Updated peak RSS |
| --- | ---: | ---: | ---: | ---: |
| 18 seconds | 12.2 ms | 10.9 ms | 60.6 MiB | 52.5 MiB |
| 120 seconds | 52.2 ms | 32.4 ms | 149.6 MiB | 61.9 MiB |
| 480 seconds | 207.6 ms | 82.0 ms | 507.5 MiB | 122.7 MiB |

Full synthetic-WAV analysis including FFmpeg also preserved all output fields.
Three-run median wall times were 43.5 → 42.8 ms (18 seconds), 88.6 → 69.7 ms
(120 seconds), 249.9 → 129.7 ms (480 seconds), and 152.9 → 113.3 ms
(900 seconds). Long files already use head/tail windows, so they are not expected
to scale like full-song FFTs. Eight real cached music files, 159–361 seconds long,
produced equivalent complete analysis against the reference; a second call
reused each temporary analysis cache without decoding. Personal caches were not
modified. These timings are local observations, not fixed performance promises.

RSS includes imported libraries and synthetic-input construction, not just FFT
scratch space. In particular, constructing a long synthetic input can dominate
the high-water mark even though actual analysis already uses head/tail windows.
Reported CPU time is for the Python process; it excludes FFmpeg child CPU time.
Do not interpret those fields as whole-station resource usage.

A separate-process HTTP client queried an isolated gevent WSGI server while two
480-second synthetic analyses ran. In three exploratory repetitions the largest
response delay fell from 395–402 ms to 5–13 ms. Typical latency was similar: the
change removes an intermittent loop blockage. This isolates numerical work;
it does not benchmark the production daemon, cold provider downloads, or TLS.
The durable HTTP benchmark repeated the result with 398–402 ms reference maxima
and 2.6–5.4 ms updated maxima. The personal running daemon was not restarted to
obtain these server results.

### Beat grid analyser (analysis version 4)

Measured against `origin/main` at `0ee18af0` with `--allow-changes`, because the
output changes on purpose. Three-run medians on this Linux workstation:

| Synthetic audio | Features, reference → current | Full pipeline with FFmpeg | Peak RSS |
| --- | ---: | ---: | ---: |
| 18 seconds | 13 → 21 ms | 43 → 54 ms | 55.2 → 57.3 MiB |
| 120 seconds | 35 → 89 ms | 69 → 152 ms | 65.3 → 66.3 MiB |
| 480 seconds | 84 → 292 ms | 131 → 337 ms | 127.3 → 127.3 MiB |
| 900 seconds (head and tail windows) | — | 110 → 203 ms | 199.5 → 199.6 MiB |

CPU time equals wall time: the pass stays on one thread. Two concurrent
480-second analyses under the gevent HTTP benchmark left the largest response
delay at 1.4–3.1 ms (reference 3.8–6.9 ms). The 53 cached previews on the
workstation took 18.2 s in total, against 11.5 s before, FFmpeg included.

### Measured magnitudes (analysis version 6)

Measured against `origin/main` at `f0135129` with `--allow-changes`, because the
output changes on purpose: notes per second (`_note_onsets`, its own 46 ms
STFT in blocks of 256 frames), spectral flatness from the spectra
`_spectral_features` already takes, and EBU R128 loudness from FFmpeg's meter
on a branch of the same decode. Three-run medians on this Linux workstation:

| Synthetic audio | Features, reference → current | Full pipeline with FFmpeg | Peak RSS |
| --- | ---: | ---: | ---: |
| 18 seconds | 20 → 31 ms | 51 → 71 ms | 65.8 → 68.5 MiB |
| 120 seconds | 85 → 138 ms | 120 → 190 ms | 75.4 → 78.9 MiB |
| 480 seconds | 289 → 495 ms | 337 → 607 ms | 137.6 → 137.4 MiB |
| 900 seconds (head and tail windows) | — | 199 → 330 ms | 210.0 → 209.7 MiB |

The note counter alone takes 0.19 s of an eight-minute song. Two concurrent
480-second analyses under the gevent HTTP benchmark left the largest response
delay at 2.8–2.9 ms (reference 2.3–3.7 ms). The 224 library songs under eight
minutes took 42.7 s with eight processes, FFmpeg included.

### Tonality analyser (analysis version 7)

Measured against `956e5344` with `--allow-changes`. The additional Hann FFT
uses 16384 samples to resolve bass semitones, half-window hops and blocks of at
most 32 frames. Key estimation uses Pearson correlation with the existing
Krumhansl profiles. Three-run medians, synthetic PCM, feature extraction only:

| Synthetic audio | Wall time, reference → current | Python CPU, reference → current | Peak RSS, reference → current |
| --- | ---: | ---: | ---: |
| 18 seconds | 33.8 → 32.1 ms | 33.6 → 32.0 ms | 55.7 → 56.8 MiB |
| 120 seconds | 145.5 → 150.9 ms | 145.1 → 150.4 ms | 63.9 → 65.3 MiB |
| 480 seconds | 506.6 → 528.5 ms | 505.4 → 527.3 ms | 123.4 → 123.3 MiB |

Reproduce with `OPENBLAS_NUM_THREADS=1 python scripts/benchmark_dj_analysis.py
--reference 956e5344 --seconds 18 120 480 --repeats 3 --allow-changes`.
This excludes FFmpeg and provider/network traffic; small differences at 18 s
are measurement variation. Analysis output changes intentionally and invalidates
the prior cache. Known-key measurements and remaining detector limitations are
in `docs/internal/dj/HANDOFF.md`, P6; `docs/internal/dj/key_probe.py` reproduces them without
writing to the station cache.

## Reproduce safely

Run resource comparisons separately from tests, builds and analysis benchmarks.
Find the actual server and browser parent PIDs before each session. Use a separate
browser profile for automation and preserve the normal profile's preferences.
Record viewport, device density, visibility, focus, NORMAL/DJ state, playback
position, cache warmth and concurrent jobs in the sample label or accompanying
notes. Keep track position and visual content equivalent across variants.

```sh
python scripts/resource_sample.py --group server=123 --group client=456 \
  --seconds 60 --label 'NORMAL playing; visible; warm cache; fixed viewport' \
  --output /tmp/soundsible-normal.json

.venv/bin/python scripts/benchmark_dj_analysis.py --reference f597171 \
  --repeats 3 --output /tmp/soundsible-dj-features.json

.venv/bin/python scripts/benchmark_dj_analysis.py --reference f597171 \
  --pipeline --seconds 18 120 480 900 --repeats 3 \
  --output /tmp/soundsible-dj-pipeline.json

.venv/bin/python scripts/benchmark_dj_analysis.py --reference f597171 \
  --http --seconds 480 --repeats 3 --output /tmp/soundsible-dj-http.json
```

The resource sampler writes process CPU/PSS/I/O and system pressure to JSON,
raw per-process GPU counters to `.gpu.txt`, and whole-board power, utilization,
clocks, memory and temperature to `.gpu.csv`. Missing counters remain missing.
A vanished or reused root PID invalidates its group, and incomplete intervals
are excluded from printed CPU means. Short-lived subprocesses can be missed;
use process accounting or a profiler when such jobs are the suspected cause.
Groups may overlap and should not be blindly added together.

The HTTP benchmark exposes only a temporary loopback server in a child process
and shuts it down afterward. Its p95 can miss a single long stall; inspect the
maximum delay as well as the percentile and number of requests. Larger workloads
may require extending the observation window. It measures two numerical jobs,
not a complete station startup.

## Acceptance and regression coverage

- Alternate original and updated timing for three 60-second samples each after
  warm-up; include NORMAL, DJ, paused, collapsed and hidden states. Check both
  themes, artwork crossfades, lyrics, reduced motion and opening/closing gestures.
- Verify visible-but-unfocused windows keep animating. Hidden presentation must
  stop while playback advances; on return, progress and lyrics catch up. Native
  window-manager behavior and synthetic lifecycle tests are separate evidence.
- Verify NORMAL and DJ hidden handoffs, seek, pause/resume, recovery and media
  controls. Automated Chromium/WebKit results do not prove locked iPhone/car
  behavior; the audio pipeline itself is unchanged by presentation gating.
- Verify silence, pulses, spectral block boundaries and long head/tail analysis;
  compare complete analysis results, cache reuse and concurrent readers. Confirm
  HTTP stays responsive during numerical work without reducing musical fidelity.
- Run `npm test` from `ui_web`, Python tests, lint and affected Playwright suites.
  Use the project's normal automatic UI-dist refresh; do not manually build it.
- Complete a later game session with recorded frame times, the same scene/camera
  and server conditions, and warm caches. Compare frame-time distributions and
  long stalls, not screenshots of instantaneous FPS. Include server only,
  client paused, NORMAL playing, DJ and a genuinely hidden client.

Performance measurements are review evidence, not fixed CI timing assertions on
shared runners. Functional invariants and bounded FFT sizes belong in tests.
