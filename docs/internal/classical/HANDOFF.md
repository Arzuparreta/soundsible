# Handoff: classical music

Living document for the classical music experience in Soundsible: what it
should be, which sources feed it, how it fits the architecture, and where
specification and development stand. Started 2026-12-07 against `main` at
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

All items are proposals until the open decisions are answered.

| ID | Item | Key files | Status |
| --- | --- | --- | --- |
| **C0** | Measurement corpus: ~50 works across periods and genres (symphony, concerto, chamber, solo keyboard, mass, opera, lied, contemporary). Measure track→work assignment, reissue grouping, excerpt detection and Deezer→YouTube Music album matching against MusicBrainz ISRC→work links as ground truth. Precedes any UI. | new | Proposed |
| **C1** | A recording of a work is one playback and queue unit: shuffle, Autoplay, Radio and removal never split its movements. | [Playback queue contract](../PLAYBACK_QUEUE_CONTRACT.md), `ui_web/src/stores/`, Android program store | Proposed |
| **C2** | Gapless playback between consecutive movements (attacca). | `ui_web/src/lib/audio.ts`, Android Media3 adapter | Proposed — web approach not studied |
| **C3** | One constant gain for a whole recording, whatever the queue context. | `levelFor()` / `albumReference()` in `ui_web/src/lib/loudness.ts` | Proposed |
| **C4** | Folder scan reads composer, work and movement tags. | `shared/audio_files.py`, `shared/models.py` | Proposed |
| **C5** | Work catalogue: composers, works, movements, catalogue numbers, keys, aliases. Prebuilt snapshot plus live MusicBrainz fallback. | new | Proposed |
| **C6** | Composer and work pages. | `ui_web/src/routes/` (lazy route), `shared/api/routes/` | Proposed |
| **C7** | Interpretations of a work from Deezer track search, grouped into recordings, reissues merged, excerpts and compilations marked. | `shared/providers/deezer.py`, new | Proposed |
| **C8** | Audio for one interpretation: resolve the whole release as a YouTube Music album and match its tracks; abstain on insufficient evidence. | `shared/catalog_resolution.py`, `shared/downloader/youtube/search.py` | Proposed |
| **C9** | Classical-aware search: catalogue numbers (Op., BWV, K., D., Hob., RV, HWV, TWV, ZWV, WoO, S., Sz., BB…), keys, "No. N", nicknames. | `shared/catalog_search.py` | Proposed |
| **C10** | Library: browse by composer and work, save an interpretation, keep work identity on collection items. | `shared/collection.py`, `collection_keys` | Proposed |
| **C11** | Extras: Radio by composer or period, scrobbling with work MBIDs, work notes. | — | Proposed |

## Open decisions

Questions for the maintainer. Answer here, then move the answer to
**Decisions**.

| ID | Question | Options considered |
| --- | --- | --- |
| **Q1** | Initial catalogue scope. | Curated canon (~220 Open Opus composers) first, or any MusicBrainz work from the start. |
| **Q2** | A chosen interpretation has no matching YouTube Music album. | Resolve movement by movement (risk of mixing performers), or show the interpretation as unavailable. |
| **Q3** | Language of canonical titles. | English (Open Opus, Apple), the listener's language, or the original language. |
| **Q4** | Opera and lied texts (librettos, song texts). | In scope or out of scope. |
| **Q5** | How the classical surfaces are enabled. | Per-account switch, or always visible. |
| **Q6** | Where the feature lives. | Inside Soundsible (proposed below), separate repository, or a plugin system. |

## Decisions

| Date | Decision | Rationale |
| --- | --- | --- |
| 2026-12-07 | This handoff is the single living record for the classical initiative. | Maintainer request. |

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

Pending **Q6**. Proposed:

- **Inside Soundsible.** A separate repository would duplicate accounts,
  library, devices, playback and the web, Android and iOS clients, and the
  playback gaps (C1–C3) would still have to be fixed in Soundsible. Soundsible
  has no plugin system; building one for one consumer adds a general mechanism
  without benefit. Lazily loaded routes (the `Podcasts` pattern with
  `asyncPage` in `ui_web/src/AuthenticatedPlayer.tsx`) already keep the code
  out of the initial bundle.
- **Core changes** (C1–C4) are general playback and library improvements and
  apply to every account.
- **Classical surfaces** (C6–C10) behind a per-account switch (pending **Q5**).
- **Instance data:** a shared SQLite store for composers, works, movements and
  the interpretation cache, keyed like the other content-addressed caches.
- **Account data:** work and recording identity on collection items through
  `collection_keys` (for example `mbwork:<mbid>`, `oowork:<id>`), following the
  [collection identity contract](../audits/COLLECTION_IDENTITY.md).
- **Catalogue delivery:** a script builds a snapshot of the main composers'
  works (Open Opus titles plus MusicBrainz movements, keys and identifiers),
  downloaded when the feature is enabled. Missing works are looked up live in
  MusicBrainz and cached, so normal use does not depend on the 1 request/s
  limit.

## Constraints

- No external API key required by default (discovery handoff principle).
- MusicBrainz: 1 request/s average per IP, meaningful User-Agent, no fixed-time
  batch jobs. Reuse `shared/providers/musicbrainz.py`.
- Deezer field-search syntax (`artist:"…" track:"…"`) returns nothing since
  2026-10; use plain queries.
- `/api/catalog/search` stays query-only (`docs/internal/ARCHITECTURE.md`).
- Levelling is one constant gain per playback unit; no limiter or compressor.
- New English UI strings count against the `ui_build` gzip ceiling; ship
  classical strings with the lazy route.
- Android shares the Solid shell; iOS is a separate Swift client.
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

## Sources

- [Open Opus](https://openopus.org/) · [openopus_api](https://github.com/openopus-org/openopus_api) · [concertmaster_api](https://github.com/openopus-org/concertmaster_api)
- [MusicBrainz API](https://musicbrainz.org/doc/MusicBrainz_API) · [Rate limiting](https://musicbrainz.org/doc/MusicBrainz_API/Rate_Limiting) · [Style / Classical / Works](https://musicbrainz.org/doc/Style/Classical/Works) · [Database download](https://musicbrainz.org/doc/MusicBrainz_Database/Download)
- [Wikidata data access](https://www.wikidata.org/wiki/Wikidata:Data_access) · [WDQS user manual](https://www.mediawiki.org/wiki/Wikidata_Query_Service/User_Manual) · [IMSLP API](https://imslp.org/wiki/IMSLP:API)
- [Apple Music Classical announcement](https://www.apple.com/newsroom/2023/03/apple-music-classical-is-here/) · [Apple Music style guide](https://help.apple.com/itc/musicstyleguide/en.lproj/itc57e6b1ce0.html)
