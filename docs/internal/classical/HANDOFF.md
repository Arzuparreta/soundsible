# Handoff: Soundsible Classic

Living document for **Soundsible Classic**, the classical music product of the
Soundsible family: what it should be, which sources feed it, how it fits the
architecture, and where specification and development stand. Started 2026-12-07 against `main` at
`b336a6d6`. Line references describe that baseline; search by symbol name if
code has moved.

## Goal

The maintainer is a classical musician. Listening to classical music in
Soundsible today is no better than on YouTube or Spotify. The target is an
experience comparable to Apple Music Classical:

- composers as first-class entities;
- canonical work names (title, key, catalogue number, nickname);
- the movements of a work, in order;
- several interpretations (recordings) of one work, with their performers in
  their roles (conductor, orchestra, ensemble, choir, soloists);
- a work that plays, queues, shuffles and levels as one unit.

Interpretations per work are desirable, not a hard requirement, and depend on
what the sources allow. The study below shows they are feasible.

This is not about the maintainer's current use. Today they already listen to
classical music in Soundsible and build playlists from the YouTube
interpretations they choose. The goal is a different experience: the listener
enters a library holding as much classical music as possible, organised the
way the repertoire is organised, with every UI/UX decision made for that
listening. Classical music is not organised by artist and album; its data
structure is different, so it gets its own product (decisions of
2026-12-07): Soundsible Classic, installable alone or beside Soundsible,
sharing a common base with it and as little else as possible.

## How to work with this document

- Read it before working on composers, works, interpretations, classical
  search, or the playback changes listed in the status table.
- Work item by item using the IDs in **Status**. When an item is refined,
  decided, started, shipped or rejected, update its row, record any decision
  in **Decisions**, and append a dated entry to the **Iteration log**.
- Open questions that only the maintainer can answer stay in **Open
  decisions** until answered; move each answer to **Decisions** with its date.
- Measurements in **Evidence** are dated. Re-measure before relying on a
  number older than a few months; providers change.
- Follow the `AGENTS.md` gates (branch, PR with one `impact:*` label, all
  checks green, full browser suite when `ui_web/` changes).
- This handoff overlaps the [discovery handoff](../discovery/HANDOFF.md)
  (sources, Artist/Album pages) and the
  [playback queue contract](../PLAYBACK_QUEUE_CONTRACT.md). Changes to those
  contracts are recorded there too.

## Status

No decisions are open. Every item is ready to specify in detail and
implement in the order given in **Implementation order**.

| ID | Item | Key files | Status |
| --- | --- | --- | --- |
| **C0** | Measurement corpus: ~50 works across periods and genres (symphony, concerto, chamber, solo keyboard, mass, opera, lied, contemporary). Measure track→work assignment, reissue grouping, excerpt detection and Deezer→YouTube Music album matching against MusicBrainz ISRC→work links as ground truth. Precedes any UI. | new | Proposed |
| **C1** | A recording of a work is one playback and queue unit: shuffle, Autoplay, Radio and removal never split its movements. | [Playback queue contract](../PLAYBACK_QUEUE_CONTRACT.md), `ui_web/src/stores/`, Android program store | Proposed |
| **C2** | Gapless playback between consecutive movements (attacca). | `ui_web/src/lib/audio.ts`, Android Media3 adapter | Proposed — web approach not studied |
| **C3** | One constant gain for a whole recording, whatever the queue context. | `levelFor()` / `albumReference()` in `ui_web/src/lib/loudness.ts` | Proposed |
| **C4** | Folder scan reads composer, work and movement tags. | `shared/audio_files.py`, `shared/models.py` | Proposed |
| **C5** | Work catalogue from the full MusicBrainz work tree (Q1 decision), cleaned, with Open Opus as a curation layer; titles in the app language with original titles as a setting (Q3 decision). Prebuilt snapshot plus live MusicBrainz fallback. | new | Proposed |
| **C6** | Classic shell screens: home, composer, work, recording and performer pages, now playing. | `ui_web/src/classic/`, `/api/classic/*` | Proposed |
| **C7** | Interpretations of a work from Deezer track search, grouped into recordings, reissues merged, excerpts and compilations marked. | `shared/providers/deezer.py`, new | Proposed |
| **C8** | Audio for one interpretation: resolve the whole release as a YouTube Music album and match its tracks; abstain on insufficient evidence. | `shared/catalog_resolution.py`, `shared/downloader/youtube/search.py` | Proposed |
| **C9** | Classical-aware search: catalogue numbers (Op., BWV, K., D., Hob., RV, HWV, TWV, ZWV, WoO, S., Sz., BB…), keys, "No. N", nicknames. | `shared/catalog_search.py` | Proposed |
| **C10** | Classic library: works, recordings, composers, performers and playlists; save an interpretation. Its own store, separate from the Soundsible library (Q7 decision), plus the explicit "Import from Soundsible" action. | `shared/classic/` | Proposed |
| **C11** | Extras: Radio by composer or period, scrobbling with work MBIDs, work notes. | — | Proposed |
| **C12** | Code boundary: player runtime, API client, device and remote layers, and design primitives importable by the Classic app without pulling in the regular player's screens; the import rule is a test. | `ui_web/src/stores/`, `ui_web/src/lib/`, `ui_web/src/design/` | Proposed |
| **C13** | Classic web app: `ui_web/classic.html` as its own Vite input, served at `/classic/`, with its own web app manifest (`id` and `scope` `/classic/`), service worker, string catalogue and payload budget. | `ui_web/vite.config.js`, `ui_web/public/`, `ui_web/src/lib/pwa.ts`, engine static routes, `shared/ensure_ui_dist.py` | Proposed |
| **C14** | Links between the apps: "Open in Soundsible Classic" and "Open in Soundsible", shown only to accounts that use both. | both apps | Proposed |
| **C15** | Mobile apps: Android as a second app from the same Gradle project (own `applicationId`, own web assets, shared native code); iOS as a second target in `ios/project.yml` sharing `SoundsibleKit`. Both ship in each `v*` release. | `android/app/build.gradle`, `ios/project.yml`, release workflows | Proposed — not verified |
| **C16** | Split the engine into three Python packages built from this repository: a base, `soundsible-base` (accounts, sessions, pairing, devices, remote control, playback state, YouTube extraction and streams, downloads and the audio pool, loudness, scrobbling, updates, storage), **Soundsible**, `soundsible-main` (song/album/artist library, Discover and recommendations, DJ with its 81 MB beat model, podcasts, Live, OpenSubsonic, universal search, lyrics, the `/player/` web app) and **Soundsible Classic**, `soundsible-classic` (`shared/classic/`, `/api/classic/*`, the `/classic/` web app). Each product package registers its routes and background services with the base at startup. | `shared/api/__init__.py` blueprint registration, `shared/`, `player/`, `models/`, `requirements*.txt`, `Dockerfile` | Proposed — largest item; needs an audit of what the base imports today |
| **C17** | Component management. Every installation is the base plus installed components. Docker: the image holds the base only; components install into the persistent `/data` volume (`SOUNDSIBLE_COMPONENTS` in `compose.yaml` chooses them on first start); git checkout: into its virtualenv; Windows: to verify (Q13). Components carry the base's version and are upgraded with it at start, as `shared/runtime_updates.py` upgrades yt-dlp. Installing or uninstalling from a client is admin-only, then the engine restarts itself with `os.execv` as `shared/updates.py` does. After installing, the web app offers the other web app, the Android APK and the iOS app. | `shared/container_entrypoint.py`, `shared/runtime_updates.py`, `shared/updates.py`, `Dockerfile`, `compose.yaml`, both web apps | Proposed |
| **C18** | Sung texts for opera, oratorio and lied. | — | Deferred until the architecture is settled and Classic has been tried (Q4 decision) |
| **C19** | Observability of resolution: each Classic resolution (catalogue match, recording grouping, release-to-album match, the Q2 choices offered and taken) writes a structured trace with sources tried, candidates, evidence, scores, the outcome and its reason; the maintainer can inspect a trace from the work or recording it belongs to, and the traces feed the C0 measurements. | `shared/classic/`, a JSONL trace beside `play-timing.jsonl`, a developer view in the Classic web app | Proposed |
| **C20** | Verify that the frozen Windows desktop engine (PyInstaller sidecar) can load component wheels downloaded at runtime, including binary dependencies such as `onnxruntime`; otherwise define the fallback (separate installers per combination). | `desktop-shell/`, PyInstaller spec | Proposed — to verify |

## Open decisions

Questions for the maintainer. Answer here, then move the answer to
**Decisions**.

| ID | Question | Options considered |
| --- | --- | --- |
| — | None open. | — |

## Decisions

| Date | Decision | Rationale |
| --- | --- | --- |
| 2026-12-07 | This handoff is the single living record for the classical initiative. | Maintainer request. |
| 2026-12-07 | Classical music gets its own experience, with its own information architecture, data model and UI/UX, not surfaces inside the regular player. | Maintainer decision: classical music is organised by composer, work, movement and performance, not by artist and album; a listener needs an experience built for that structure. Supersedes the "classical surfaces behind a per-account switch" proposal. |
| 2026-12-07 | Name: **Soundsible Classic**. Code names `classic` (`shared/classic/`, `ui_web/src/classic/`, `/api/classic/*`). | Maintainer decision (Q8). |
| 2026-12-07 | ~~The listener moves between the experiences with a switch inside the app, not a separate app.~~ Superseded the same day, see below. | Maintainer decision (Q5). |
| 2026-12-07 | Isolation requirement: someone who uses only Soundsible or only Soundsible Classic must not carry the other in the engine, in the app payload or anywhere else; only people who use both carry both. For people who use both, the experience not in use must cost as little as possible while the other is in use. Applies as far as technically possible; each remaining cost is listed in **Isolation**. | Maintainer requirement (Q5). |
| 2026-12-07 | Soundsible Classic is its own product, installed separately: its own installable web app, its own Android app and its own iOS app, each with its own icon. No switch inside either app; links open the other. Same station, same account. | Maintainer decision after comparing four architectures (one app with sections; one app, two interfaces in one document; one app, two documents; two apps). Two apps is the only option where someone using one carries nothing of the other on their device. Supersedes the in-app switch and resolves the former Q10 (mobile delivery). |
| 2026-12-07 | Classic's server code is a separate package that only people who want Classic install. Soundsible and Soundsible Classic are each installable alone; people who use both carry each only as far as unavoidable while using the other. The best possible install flow, in both directions, from both web apps. | Maintainer decision (Q6), with the clarification that the separation is of products, not only of the Classic code. Leads to C16, C17, Q12 and Q13. |
| 2026-12-07 | Separate listener data per product: saved music, playlists and listening history are not shared. Shared only what the listener does not see: account, devices and downloaded audio files deduplicated on disk. Classic offers an explicit "Import from Soundsible" action that reads the Soundsible playlists once and adds the works it recognises. | Maintainer agreed (Q7). |
| 2026-12-07 | No code blocks the two apps from playing at once. Each app keeps the standard platform behaviour of a music app, so they relate to each other as Soundsible relates to any other music app. Desktop browsers play two apps at once with no trade-off. On Android the app requests audio focus and pauses itself when another app takes it (`ProgramAudioFocus.kt`); since Android 12 the system also fades out the app that loses focus. On iOS the `.playback` category with `.longFormAudio` policy (`AudioSessionController.swift`) is not mixable, so the system interrupts other non-mixable audio. Making either app mixable would cost: on Android, no reaction to calls, navigation prompts or other music; on iOS, `.mixWithOthers` apps lose the lock-screen and Control Center controls. | Maintainer decision (Q11): allow both where the platform allows it, do not interfere. Corrects an earlier statement in this study that the systems themselves stop the other app: on Android it is the app's own focus code following the platform convention. Mobile browser behaviour for two installed web apps is to be verified on devices. |
| 2026-12-07 | Three-package split confirmed: base, Soundsible, Soundsible Classic. Installing one product never installs the other; both share one base. | Maintainer confirmed (Q12). |
| 2026-12-07 | Catalogue scope: build from the bottom up, from the full MusicBrainz work catalogue from the start; cleaning the data (original-language titles, arrangements, uneven quality) is accepted work. Open Opus serves as a curation layer on top (clean titles, popular and recommended works), not as the limit of the catalogue. | Maintainer decision (Q1). Interpretation of "de abajo a arriba" recorded here; correct it if wrong. |
| 2026-12-07 | Soundsible Classic does not lie to the listener or hide what it did. When an interpretation cannot be played as one release, the listener is told and offered choices. Movement-by-movement resolution, which can mix performances, only happens when the listener chooses it, with a visible warning. | Maintainer decision (Q2 principle). Applies to every resolution decision in Classic, not only Q2. |
| 2026-12-07 | Titles show in the language of the app by default, with a setting to show original titles. Proposed fallback when no title exists in the app language: English, then the original. | Maintainer decision (Q3). MusicBrainz aliases carry locales for well-known works; coverage for less-known works is to be measured in C0. |
| 2026-12-07 | Sung texts (librettos, song texts, translations) are in scope, but nothing is designed until the architecture is settled and a working Classic has been tried. | Maintainer decision (Q4). Deferred, not rejected. |
| 2026-12-07 | Soundsible Classic installs the same ways Soundsible does (Docker, git checkout with `run.py`, Windows desktop), and a station manages its components from a client: an admin installs and uninstalls Soundsible or Soundsible Classic from either web app. | Maintainer decision (Q13). Leads to the component model in C17. |
| 2026-12-07 | Package names: `soundsible-base` for the base, `soundsible-main` for the Soundsible product, `soundsible-classic` for Soundsible Classic. The products keep their visible names, Soundsible and Soundsible Classic. | Maintainer decision (Q14, Q15). |
| 2026-12-07 | When an interpretation cannot be played as one release, Classic offers all six choices to start with: (1) another release of the same recording, automatic, with the release shown; (2) for missing movements only, say which and offer the choices below for them; (3) other playable interpretations of the work, with their status; (4) a single YouTube video of the whole work, labelled as a different source that may be a different performance, chosen by the listener; (5) movement-by-movement search chosen by the listener, each movement marked verified or unverified; (6) unavailable, with a later retry. The interpretations list shows each one's status once known, without blocking. Expected to change after use. | Maintainer decision (Q2). |
| 2026-12-07 | During development, favour observability for the maintainer: every resolution decision in Classic (sources tried, candidates, evidence, scores, the choice made and why) is recorded and inspectable. | Maintainer request (Q2). Leads to C19. |
| 2026-12-07 | Components are downloaded from the assets of each `v*` GitHub release, verified with a SHA-256 manifest, and carry the base's version. Uninstalling keeps the component's data, so reinstalling restores it; deleting the data is a separate explicit action. Whether the Windows desktop engine can load downloaded components is verified when possible (C20). | Maintainer decision (Q13). |
| 2026-12-07 | iOS is in scope. | Maintainer decision (Q9). The iOS client has never been installed on a device; Classic on iOS depends on that client being validated first. |

## Current gaps in Soundsible

Facts from the code at `b336a6d6`:

| Gap | Where | Effect on classical listening |
| --- | --- | --- |
| No composer, work or movement concept. | `Track` in `shared/models.py`; `shared/audio_files.py` reads no `COMPOSER`, `WORK`, `MOVEMENTNAME` or `MOVEMENT` tags. | No browsing by composer or work, even for files tagged by Picard. |
| Each movement is resolved to YouTube on its own from `(artist, title)`. | `resolve_upload()` in `shared/catalog_resolution.py`. | A four-movement symphony costs four searches, and each can pick a different performance. |
| Album levelling applies only when the queue context is `album`, shuffle is off and every track is measured. | `levelFor()` in `ui_web/src/lib/loudness.ts`. | Measured movements played from a playlist or Autoplay get per-track gains, so a quiet slow movement is raised against a loud finale. Unmeasured streams all get the same fixed cut, which preserves dynamics. |
| No gapless playback outside DJ mode. | Nothing outside `shared/dj/` mentions it. | Attacca transitions (Beethoven 5, III→IV) are interrupted. |
| Shuffle, Autoplay and Radio operate on tracks. | Queue contract. | Shuffle separates the movements of a work. |
| Deezer metadata: `artist` is a performer; the composer appears only in album `contributors` (role `Main`) or in the title prefix; no performer roles. | `shared/providers/deezer.py` consumers. | Composer and roles must be derived. |

## Evidence

Measured 2026-12-07 with direct requests (method in **Probe method**).

### Work catalogue sources

| Source | Facts | Role |
| --- | --- | --- |
| **MusicBrainz** (core data CC0; 1 request/s average per IP, meaningful User-Agent required; 503 beyond) | Beethoven Symphony No. 5 (`d03bff61-26fc-301b-98ac-4d8e85771cbc`): 4 movement works via forward `parts` relations with `ordering-key` 1–4 and attribute `movement`; `Key` attribute `C minor`; many aliases with locales; `composer` artist relation. Work counts by composer (browse `work?artist=`, includes movements and arrangements): Beethoven 3042, Bach 8438, Telemann 5240, Hummel 495, Zelenka 527, Fanny Mendelssohn 224, Saariaho 351. Some titles are in the original language (`Всенощное бдение, op. 37`). | Backbone for the work tree and identifiers. |
| **Open Opus** (`api.openopus.org`, data CC0, code GPL-3.0) | Live, reports version 1.20.6; public repo last commit 2024-02-03. ~220 composers. Works carry `title` (catalogue number embedded), `subtitle`, `searchterms`, `popular`, `recommended`, `genre` (Chamber, Keyboard, Orchestral, Stage, Vocal). Work counts: Beethoven 344, Bach 981, Telemann 578, Hummel 108; Zelenka, Fanny Mendelssohn and Saariaho absent. Full dump at `/work/dump.json`. Fuzzy `POST /dyn/work/guess`. No recordings data. | Curated display titles and "popular/recommended" for the canon. Static: treat as a snapshot. |
| **Wikidata** (CC0) | Works with composer (P86): Bach 1237 (995 with catalogue code P528, 415 with MusicBrainz work ID P435), Beethoven 355 (16 / 184), Telemann 68 (30 / 23), Hummel 15, Zelenka 11, Fanny Mendelssohn 16. Query service v1: 60 s deadline, 60 s processing per 60 s, 5 parallel queries per IP; may degrade from February 2027 (v2 exists). | Nicknames, descriptions, portraits. Not a backbone. |
| **IMSLP** | Public worklist API (`API.ISCR.php`, composers `type=1`, works `type=2`); fields not documented; wiki content CC BY-SA 4.0. | Not evaluated further. |

### Interpretation sources

| Source | Facts |
| --- | --- |
| **Deezer** (no key) | Label catalogues present: DG, Decca, Archiv, Hyperion, Alpha, harmonia mundi, Sony Classical, Warner Classics. Tracks carry `isrc`, `duration`, `track_position`, `disk_number`; titles like `Symphony No. 5 in C Minor, Op. 67: I. Allegro con brio` (DG prefixes `Beethoven:` and repeats the work). Album `contributors` on the Kleiber DG album: Wiener Philharmoniker, Ludwig van Beethoven, Carlos Kleiber, all `Main`. Track search grouped by album (3 pages of 100, title filtered by regex): Beethoven 5 → 158 albums in 1.6 s, 56 with ≥2 movements; Hummel trumpet concerto → 32 albums (26 with ≥2), Zelenka Missa votiva → 3, Saariaho *L'Amour de loin* → 4. The same Kleiber performance appears in at least 4 albums (original, complete box, anniversary and single-movement compilations). |
| **Deezer ISRC → MusicBrainz work** (`/ws/2/isrc/<isrc>?inc=work-rels`) | 10 of 24 sampled tracks reached a work. Hits: Kleiber/DG, Currentzis/Sony (Beethoven 5), Telemann/Archiv, Bruckner/DG, Rachmaninoff/Hyperion, Zelenka/Alpha, Haydn/Decca. Misses: Mahler 9/Sony, Winterreise/Decca, Goldberg/Nonesuch, Brahms/Maestoso, Chopin/Denon, Shostakovich/Halidon. |
| **MusicBrainz recordings of a work** (`/ws/2/recording?work=<mbid>`) | Beethoven 5: 84 recordings linked to the parent work, 811 to movement I. First page of 100 for movement I: 7 with ISRC; several credited `[unknown]` or from budget compilations. Useful as a cross-check, weak as the interpretation list. |
| **Concertmaster** (Open Opus client for Spotify, GPL-3.0) | Precedent for the same design: track search with the work's search terms plus composer; tracks grouped by album id as one recording; composer must be the first credit; title or catalogue-number regex decides membership; compilation flag when the work's single-track ratio is below 0.7 or the album title matches terms such as "best", "greatest", "relax"; curated overlay table (`verified`, `wrongdata`, `spam`, `badquality`); performer roles from Open Opus `POST /dyn/performer/list`. |

### Audio source

| Source | Facts |
| --- | --- |
| **YouTube Music albums** (yt-dlp) | `https://music.youtube.com/search?q=…#albums` with `extract_flat=True` returns `MPREb_…` browse ids in ~1 s (no titles). Extracting one with `extract_flat="in_playlist"` follows to the `OLAK5uy_…` playlist with every track id and duration in 0.4–1.6 s (8 to 152 tracks). Track `channel` is not reliable: the Kleiber complete-recordings box listed `Herbert von Karajan` on Beethoven 5. |
| **Deezer album ↔ YouTube Music album matching** | Search by Deezer album title + main artist, compare track count and durations. Zelenka/Collegium 1704 (20 tracks): max relative difference 2.2 %. Haydn & Hummel/Balsom (12): 1.1 %. Saariaho/Nagano (30): same count, different track order, so positional comparison fails (2.14). ~2 s per album. Kleiber DG Beethoven 5: Deezer 439/594/308/660 s vs YouTube Music 442/602/309/662 s (a different master of the same performance). |
| **Free and public-domain audio** | Musopen, Internet Archive, IMSLP (reports 95,129 recordings). Not evaluated; small and mostly historic. Optional later source. |

## Interpretations: cost and identity

Listing interpretations and resolving audio are separate steps:

- **Listing K interpretations of a work** costs 1–3 Deezer search pages plus
  linear grouping; no audio is resolved.
- **Playing one interpretation** costs one YouTube Music album search and one
  album extraction (~2 s). Matching its n tracks is an n×n title and duration
  assignment, with n ≤ ~100: negligible.
- **Today** a work costs one YouTube search per movement, each with its own
  chance of switching performer. Resolving the release as a unit is cheaper
  and keeps the performance intact.

The hard problems are identity, not cost:

1. **Track → work.** Parse titles; match catalogue numbers, keys and "No. N";
   use ISRC → MusicBrainz work when it exists.
2. **Reissues → one performance.** Same ISRC; otherwise same performers,
   recording year and durations within tolerance.
3. **Excerpts and compilations.** Check whether a recording covers every
   movement of the work.
4. **Release → YouTube Music album.** Order-independent assignment by title
   and duration, plus track count and album title. Abstain when evidence is
   insufficient, as `ambiguous_recording` does today. Never trust YouTube
   artist fields for identity.

## Architecture proposal

Decided: Soundsible Classic is a separate product with its own web, Android
and iOS apps and its own server package, under the isolation requirement. The
sections below separate what the listener sees from what the code shares.

### Precedent: the TV experience

`/tv/` is already a second experience on the same engine:
`ui_web/tv.html` is a second Vite input (`rollupOptions.input` in
`ui_web/vite.config.js`), `ui_web/src/tv/` holds its own shell, router, focus
navigation and screens, and it reuses the existing account, catalogue,
collection, queue, audio, session and remote-command code
([TV handoff](../tv/HANDOFF.md)). The stores under `ui_web/src/stores/` import no
component or route, so the headless player runtime is already separable from
the regular player's screens. The Classic web app follows the same pattern:
its own HTML entry at `/classic/`, its own installable manifest and service
worker, sharing the platform code at build time.

### Layers

| Layer | Shared or separate | Content |
| --- | --- | --- |
| Engine process, accounts, sessions, pairing, devices, remote control, Socket.IO | Base (`soundsible-base`) | One station, one login, one device list for both products. Live moves to `soundsible-main` (C16). |
| Audio acquisition and playback infrastructure | Base | YouTube candidates and stream extraction (`shared/catalog_resolution.py`, `shared/preview_streams.py`, `shared/preview_cache.py`), downloads and the content-addressed audio pool, loudness measurement, scrobbling, Android Media3 and offline copies. |
| Web player runtime | Shared at build time, extended | `ui_web/src/stores/` (transport, queue, runtime, remote commands), `ui_web/src/lib/audio.ts`, loudness rules. Extended once for both experiences: playback units (C1), gapless (C2), unit-level gain (C3). |
| Providers | Base, extended | `shared/providers/deezer.py`, `shared/providers/musicbrainz.py` (work, recording and ISRC lookups added), Open Opus and Wikidata clients added. |
| Domain model and catalogue | Separate | `shared/classic/`: composers, work trees, recordings with performer roles, releases, title and catalogue-number parsing, recording grouping, release-to-album matching. Instance store for the catalogue and interpretation cache; a separate per-account store for the Classic library. |
| API | Separate | `/api/classic/*`, present only when the Classic package is installed (C16). The regular `/api/catalog/*` contract does not change. |
| UI shell, information architecture, screens | Separate | `ui_web/src/classic/`: its own navigation, home, composer, work, recording and performer pages, library, search, now playing and queue presentation, in its own chunks. |
| Design system | Shared primitives, separate compositions | `ui_web/src/design/` primitives (buttons, rows, rails, sections, artwork, skeletons, menus) and tokens; Classic components live in `ui_web/src/classic/`. |
| Strings | Separate catalogue | Classic strings ship with the Classic shell, so they do not count against the regular shell's `ui_build` gzip ceiling. |

### Import rule

- `ui_web/src/classic/**` may import the platform (`stores/`, `lib/`,
  `design/`, `types/`) and never the regular player's `routes/` or
  `components/`.
- The platform never imports `src/classic/`, `src/tv/` or regular screens.
- The regular player never imports `src/classic/`, and the Classic app never
  imports the regular player; each Vite entry bundles only the platform plus
  its own code.
- C12 turns this into a test so a violation fails CI. Where the regular player
  keeps logic inside a component that classical also needs, it moves to the
  platform first.

### Keeping both experiences in parallel

- One repository, one base, one CI. A change to a shared layer runs the
  tests and browser specs of every shell that uses it, so drift shows up in
  the pull request that causes it.
- Shared behaviour is specified once: the playback-unit semantics go in the
  [playback queue contract](../PLAYBACK_QUEUE_CONTRACT.md), not in each shell.
- Each experience owns its screens outright. There is no shared screen with
  "if classical" branches.

### Joining the experiences

- Same station and account: signing in to one app on a station signs in to
  the other on the same origin (same session cookie); mobile apps pair with
  the station each on their own.
- Links between the apps (C14), shown only to accounts that use both.
- Listener data is separate (Q7 decision); the two apps may play at once
  where the platform allows it (Q11 decision).
- Each web app can install the other product on the station (C17).

### Isolation

Who carries what. "Regular" is the existing Soundsible.

| Resource | Regular only | Classic only | Both, while using one |
| --- | --- | --- | --- |
| Web app | Classic is never requested or installed | Regular is never requested or installed | Each app loads only its own code; the other uses no memory |
| Android | Classic app not installed | Regular app not installed | Two apps; the one not open runs nothing |
| iOS | Classic app not installed | Regular app not installed | Same |
| Engine code | Classic package not installed: no files | Soundsible package not installed: no files, no DJ model, once C16 lands | Both installed and loaded |
| Engine background work | None from Classic | None from Soundsible, once C16 lands | Demand-owned jobs (`shared/work.py`) only while a client of that app holds interest; no scheduled Classic job |
| Databases | Classic catalogue and Classic library are separate SQLite files, created on first use | Regular discovery and DJ stores unused | Queries of one never touch the other's files |
| Catalogue snapshot | Never downloaded | Downloaded on first use | Downloaded once |
| Shared player code (C1–C3) | Included in the regular app | Included in the Classic app | In both |

Remaining costs: the base, which every installation needs; the shared
player features C1–C3; and, until C16 lands, the Soundsible features inside a
Classic-only station.

### Classical domain model

| Entity | Meaning | Main source |
| --- | --- | --- |
| Composer | Person with dates, period, portrait. | Open Opus, MusicBrainz, Wikidata |
| Work | Composition with canonical title, catalogue number, key, genre/form, year, instrumentation; a tree of parts (movements, acts, numbers). | MusicBrainz `parts` tree, Open Opus titles |
| Recording | One performance of a work: performers with roles, year, completeness. Reissues of the same performance are one recording. | Deezer releases, ISRC, MusicBrainz |
| Release | A published album carrying one or more recordings, with label and track list. | Deezer |
| Track | Audio unit of one part of one recording on one release. | Deezer, YouTube Music, local files |
| Source | Playable bytes: YouTube video, downloaded file. | Existing acquisition layer |

The Classic library is its own store (Q7 decision): it never creates or
reads Soundsible collection items. What the two products share is the audio
layer of the base: a Classic track's source is a YouTube video or a file in the
content-addressed audio pool, so a recording downloaded from either product is
one file on disk.

### Rejected alternatives

| Alternative | Why not |
| --- | --- |
| Classical surfaces inside the regular player | Rejected by the maintainer (decision of 2026-12-07). |
| One app with a switch, both interfaces in one document | Instant switch with playback continuing, but the other interface stays in memory after the first switch and the mobile binaries carry both. Superseded by the two-app decision. |
| One app with a switch, two documents | Switch reloads the page and stops playback on the web; mobile binaries carry both. Superseded by the two-app decision. |
| Separate repository | The Classic app still needs accounts, devices, playback, acquisition and clients; it would copy them or depend on them across repositories, and shared changes would no longer be tested against both experiences in one pull request. |
| General plugin system for third parties | Not needed. The base loads only first-party components (`soundsible-main`, `soundsible-classic`) released with it at the same version (C16, C17). |
| Separate engine or service | Two processes, two logins, two device registries for one listener. |
| Classic as a module inside the Soundsible engine, enabled by a setting | Classic's files would be in every Soundsible installation, and Classic could not be installed without Soundsible. Rejected by Q6. |

### Catalogue delivery

The catalogue is built from the bottom up from all of MusicBrainz (Q1
decision). A script builds a snapshot from the MusicBrainz data dumps (core
data CC0): classical work trees with their parts, composers, aliases with
locales, keys and catalogue attributes, cleaned, with Open Opus titles and
popular/recommended flags as a curation layer. It is published as an asset of
each `v*` release, downloaded on first use and refreshed with the component.
Works missing from it are looked up live in MusicBrainz and cached, so normal
use does not depend on the 1 request/s limit.

Open technical points for C5: the rule that selects classical works from
MusicBrainz (it has no reliable genre on works; candidates are composer lists
from Open Opus and Wikidata, work types, parts trees and catalogue
attributes), the snapshot size, and the cleaning rules, each measured in C0.

## Implementation order

Proposed. Each step is one or more pull requests; later steps depend on the
earlier ones.

1. **Evidence and audit, no behaviour change.** C0 (measurement harness and
   corpus, committed with its results), the import audit that C16 needs (what
   each part of the engine imports and starts today), and C20 (Windows
   component loading).
2. **Component mechanism in the base.** The interface a component uses to
   register routes, background services, settings and stores; Classic is a
   component from its first commit. Moving the Soundsible features out of the
   base into `soundsible-main` (rest of C16) proceeds incrementally, guided by
   the audit.
3. **Classic server core.** C5 catalogue, C7 interpretations, C8 audio
   resolution with the Q2 choices, and C19 traces, behind `/api/classic/*`.
4. **Classic web app.** C12 code boundary, C13 entry at `/classic/`, C6
   screens, and the shared player features C1–C3.
5. **Library, search and joins.** C10 library and import, C9 search, C14
   links, C17 install and uninstall from either web app.
6. **Devices and extras.** C15 Android and iOS apps (iOS after the iOS client
   is validated), C4 tag reading, C11 extras. C18 waits for its decision.

## Constraints

- Classic never lies to the listener or hides what it did (decision of
  2026-12-07): uncertain identity, missing audio or a mixed source is shown,
  and the listener chooses what happens next.
- No external API key required by default (discovery handoff principle).
- MusicBrainz: 1 request/s average per IP, meaningful User-Agent, no fixed-time
  batch jobs. Reuse `shared/providers/musicbrainz.py`.
- Deezer field-search syntax (`artist:"…" track:"…"`) returns nothing since
  2026-10; use plain queries.
- `/api/catalog/search` stays query-only (`docs/internal/ARCHITECTURE.md`).
- Levelling is one constant gain per playback unit; no limiter or compressor.
- New English UI strings count against the `ui_build` gzip ceiling; ship
  Classic strings with the Classic shell.
- The Android app is built from the Solid web code; the iOS app is a separate
  Swift client sharing `SoundsibleKit`.
- Measure against objective references; no hand-tuned taste constants.

## Probe method

The 2026-12-07 numbers came from short throwaway scripts using these requests
(Python `urllib` with a `Soundsible-research` User-Agent, ≥1.2 s between
MusicBrainz calls, yt-dlp from the repository venv):

- MusicBrainz work search: `work/?query=work:"Symphony no. 5" AND arid:<composer mbid>`.
- Work tree: `work/<mbid>?inc=work-rels+artist-rels+aliases+recording-rels`.
- Recordings of a work: `recording?work=<mbid>&limit=100&inc=artist-credits+isrcs`.
- ISRC to work: `isrc/<isrc>?inc=work-rels`.
- Work counts: `work?artist=<mbid>&limit=1` → `work-count`.
- Open Opus: `composer/list/search/<name>.json`, `work/list/composer/<id>/genre/all.json`.
- Wikidata: SPARQL counting `?w wdt:P86 ?composer` with optional P528, P435, P826.
- Deezer: `search/track?q=<composer work>&limit=100&index=<0,100,200>`, `search/album`, `album/<id>`, `album/<id>/tracks`, `track/<id>`.
- YouTube Music: album search and extraction as described in **Audio source**.

C0 replaces these with a reproducible harness committed with its results.

## Iteration log

- **2026-12-07** — Initial study: current gaps, source evidence, cost model,
  architecture proposal, phases C0–C11 and open decisions Q1–Q6.
- **2026-12-07** — Maintainer decided classical gets its own experience.
  Architecture rewritten around the `/tv/` precedent: one engine and
  repository, a third UI entry with its own shell and domain model, shared
  platform layers. Added C12–C15 and Q7–Q9; Q5 and Q6 reworded.
- **2026-12-07** — Maintainer answered Q5 (switch inside the app, with the
  isolation requirement), Q8 (Soundsible Classic) and Q9 (iOS in scope).
  Replaced the separate `/classical/` document with shell selection at boot
  in one document, added the **Isolation** table, C16 and Q10, and reworded
  Q7 as concrete data-sharing cases.

- **2026-12-07** — Compared four architectures (one app with sections; one
  app with two interfaces in one document; one app with two documents; two
  apps; plus a separate product). Maintainer chose two apps: Soundsible Classic
  is installed separately on web, Android and iOS. Rewrote C12–C15, the
  joining and isolation sections; Q6 now covers the engine placement; former
  Q10 resolved; added Q11.

- **2026-12-07** — Maintainer answered Q6 (separate package; each product
  installable alone; install flows in both directions), Q7 (separate listener
  data, explicit import) and Q11 (no blocking code; standard platform audio
  behaviour; corrected the earlier claim about Android and iOS). Rewrote C16
  as a three-package split of the engine, added C17, Q12–Q14.

- **2026-12-07** — Maintainer confirmed the three-package split (Q12) and
  answered Q1 (full MusicBrainz catalogue, bottom up), Q3 (app language with an
  original-titles setting) and Q4 (sung texts in scope, deferred). Q2 reduced
  to its details after the no-hiding principle was decided. Added C18.

- **2026-12-07** — Maintainer answered Q13 (same install methods as
  Soundsible; components installed and uninstalled from a client) and Q14
  (`soundsible-base`). Wrote the proposed Q2 choices, rewrote C17 as a
  component model, reworded Q13 to its details and added Q15.

- **2026-12-07** — Maintainer chose the package names (Q15):
  `soundsible-base`, `soundsible-main`, `soundsible-classic`.

- **2026-12-07** — Maintainer answered Q2 (offer all six choices to start;
  favour observability during development) and Q13 (release assets with
  SHA-256, keep data on uninstall with a separate delete, verify Windows).
  No open decisions remain. Added C19 (resolution traces) and C20 (Windows
  component loading).

- **2026-12-07** — Consolidated for implementation: title, goal and
  architecture text brought in line with the decisions (base layer, separate
  Classic library store, full-MusicBrainz catalogue delivery, first-party
  components only); status rows ordered by ID; added **Implementation order**.

## Sources

- [Open Opus](https://openopus.org/) · [openopus_api](https://github.com/openopus-org/openopus_api) · [concertmaster_api](https://github.com/openopus-org/concertmaster_api)
- [MusicBrainz API](https://musicbrainz.org/doc/MusicBrainz_API) · [Rate limiting](https://musicbrainz.org/doc/MusicBrainz_API/Rate_Limiting) · [Style / Classical / Works](https://musicbrainz.org/doc/Style/Classical/Works) · [Database download](https://musicbrainz.org/doc/MusicBrainz_Database/Download)
- [Wikidata data access](https://www.wikidata.org/wiki/Wikidata:Data_access) · [WDQS user manual](https://www.mediawiki.org/wiki/Wikidata_Query_Service/User_Manual) · [IMSLP API](https://imslp.org/wiki/IMSLP:API)
- [Apple Music Classical announcement](https://www.apple.com/newsroom/2023/03/apple-music-classical-is-here/) · [Apple Music style guide](https://help.apple.com/itc/musicstyleguide/en.lproj/itc57e6b1ce0.html)
