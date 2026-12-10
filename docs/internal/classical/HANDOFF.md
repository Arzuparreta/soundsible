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

C21–C31 come from the structural review of PR #611 (see **Structural
review**). C21–C29 are done in PR #611; C30 and C31 are what that review left
open. Layout A (S1) is decided, see **Decisions**. C32–C37 come from the
product and data pass that followed it in the same pull request. C38–C43 come
from the library and saving pass after it. C44 comes from the core review of
2026-12-08 (see **Core review**). C45 comes from the study of a wrongly
imported work the same day. C46 and C47 come from the maintainer's report, the
same day, that recordings listed first as "found" failed to play, and from the
request that followed it: one decision structure for all of Soundsible's
matching.

| ID | Item | Key files | Status |
| --- | --- | --- | --- |
| **C0** | Measurement corpus: ~50 works across periods and genres (symphony, concerto, chamber, solo keyboard, mass, opera, lied, contemporary). Measure track→work assignment, reissue grouping, excerpt detection and Deezer→YouTube Music album matching against MusicBrainz ISRC→work links as ground truth. Precedes any UI. | `shared/classic/corpus.py`, `scripts/classic_corpus_eval.py`, [C0_BASELINE.md](C0_BASELINE.md) | Implemented (fixture baseline committed; opt-in `--mode live` ready) |
| **C1** | A recording of a work is one playback and queue unit: shuffle, Autoplay, Radio and removal never split its movements. | [Playback queue contract](../PLAYBACK_QUEUE_CONTRACT.md), `ui_web/src/lib/playbackQueue.ts`, `ui_web/src/stores/queue.ts`, `ui_web/src/stores/transport.ts` | Implemented on web (Android follow-up open) |
| **C2** | Gapless playback between consecutive movements (attacca). | `ui_web/src/lib/audio/transport.ts`, `ui_web/src/stores/queue.ts`, `ui_web/src/stores/runtime.ts` | Implemented on web (pre-EOF deck handover + `ended` fallback) |
| **C3** | One constant gain for a whole recording, whatever the queue context. | `levelFor()` / `albumReference()` in `ui_web/src/lib/loudness.ts`, `ui_web/src/stores/transport.ts` | Implemented |
| **C4** | Folder scan reads composer, work and movement tags. | `shared/media/audio_files.py` (`read_tags`), `shared/classic/library.py` | Implemented |
| **C5** | Work catalogue from the full MusicBrainz work tree (Q1 decision), cleaned, with Open Opus as a curation layer; titles in the app language with original titles as a setting (Q3 decision). Prebuilt snapshot plus live MusicBrainz fallback. | `shared/providers/musicbrainz.py`, `shared/classic/{openopus,wikidata,seed_data,catalogue}.py` | Implemented |
| **C6** | Classic screens inside the shared shell (C12): home, composer, work (movements and interpretations), recording, performer, Classic library and search pages, the Classic settings sections, and Classic's presentation of the current recording in Now Playing and the queue (work, movement, performers). Composed only from the shared shell and the `ui_web/src/design/` primitives; no visual style of its own. | `ui_web/src/classic/`, `ui_web/src/classic/screens/`, `ui_web/src/classic/{classicPlayer,classicSettings}.tsx`, `ui_web/src/design/{Notice,Tag}.{tsx,module.css}`, `shared/classic/routes.py` | Implemented (composed on shared shell & `design/` primitives; zero bespoke CSS or raw HTML controls) |
| **C7** | Interpretations of a work from Deezer track search, grouped into recordings, reissues merged, excerpts and compilations marked. | `shared/providers/deezer.py`, `shared/classic/interpretations.py` | Implemented |
| **C8** | Audio for one interpretation: resolve the whole release as a YouTube Music album and match its tracks; abstain on insufficient evidence. | `shared/downloader/youtube/search.py`, `shared/classic/resolver.py` | Implemented (Hungarian assignment + all 6 Q2 listener choices) |
| **C9** | Classical-aware search: catalogue numbers (Op., BWV, K., D., Hob., RV, HWV, TWV, ZWV, WoO, S., Sz., BB…), keys, "No. N", nicknames. | `shared/classic/parser.py`, `shared/classic/catalogue.py` | Implemented |
| **C10** | Classic library: works, recordings, composers, performers and playlists; save an interpretation. Its own store, separate from the Soundsible library (Q7 decision), plus the explicit "Import from Soundsible" action. | `shared/classic/library.py`, `ui_web/src/classic/library.ts`, `ui_web/src/classic/screens/{Library,Playlist}.tsx`, `ui_web/src/classic/SoundsibleImportPanel.tsx` (Settings → Import) | Implemented |
| **C11** | Extras: Radio by composer or period, scrobbling with work MBIDs, work notes. | `shared/classic/routes.py` (`/api/classic/radio`), `ui_web/src/classic/playback.ts` | Partial (composer & epoch radio implemented; work-MBID scrobbling & notes remain) |
| **C12** | Shared shell and code boundary. The application shell and the chrome every product needs move from `ui_web/src/components/` (and `routes/Login.tsx`) into `ui_web/src/shell/`, which takes a product configuration: navigation destinations, routes, settings sections, Now Playing presentation of the current item, brand name and icon, and optional product slots. Soundsible is ported onto it with no visible change; Classic mounts the same shell with its own configuration. The string catalogue splits into a shared shell catalogue and product catalogues. The import rule is a test. | `ui_web/src/app.tsx`, `ui_web/src/main.tsx`, `ui_web/src/AuthenticatedPlayer.tsx`, `ui_web/src/shell/`, `ui_web/src/lib/i18n.tsx`, `ui_web/src/lib/i18n/{shell,main,tv}/`, `ui_web/src/classic/{boundary,chunkIsolation}.test.ts`, `ui_web/scripts/check-chunks.mjs` | Implemented (shared shell extracted, `main`/`tv`/`classic` string catalogs split across `en`/`es`/`fr`/`zh`, static import tests + built `.vite/chunk-graph.json` isolation gate in CI) |
| **C13** | Classic web app: `ui_web/classic.html` as its own Vite input, served at `/classic/`, with its own web app manifest (`id` and `scope` `/classic/`), service worker, string catalogue and payload budget. | `ui_web/vite.config.js`, `ui_web/classic.html`, `ui_web/public/classic-*`, `shared/api/__init__.py`, `shared/ensure_ui_dist.py` | Implemented |
| **C14** | Links between the apps: "Open in Soundsible Classic" and "Open in Soundsible", shown only to accounts that use both. | `ui_web/src/shell/ComponentsNotice.tsx`, `ui_web/src/components/soundsibleProduct.tsx`, `ui_web/src/classic/classicProduct.tsx`, `shared/components.py` | Implemented |
| **C15** | Mobile apps: Android as a second app from the same Gradle project (own `applicationId`, own web assets, shared native code); iOS as a second target in `ios/project.yml` sharing `SoundsibleKit`. Both ship in each `v*` release. | `android/app/build.gradle`, `ios/project.yml`, release workflows | Proposed — not verified (follow-up) |
| **C16** | Split the engine into three Python packages built from this repository: a base, `soundsible-base`, **Soundsible**, `soundsible-main`, and **Soundsible Classic**, `soundsible-classic`. | `shared/components.py`, [C16_IMPORT_AUDIT.md](C16_IMPORT_AUDIT.md), `shared/api/__init__.py` | Partial (registry + runtime mounting + AST audit done; physical wheel split of `soundsible-main` open) |
| **C17** | Component management. | `shared/components.py`, `shared/api/routes/components.py`, `shared/container_entrypoint.py`, `ui_web/src/shell/ComponentsNotice.tsx`, `ui_web/src/classic/screens/ClassicSettings.tsx` | Implemented (state registry, admin API & UI, keep/delete data, SHA-256 verification; wheel downloads follow C16) |
| **C18** | Sung texts for opera, oratorio and lied. | — | Deferred until the architecture is settled and Classic has been tried (Q4 decision) |
| **C19** | Observability of resolution: each Classic resolution writes a structured trace with sources tried, candidates, evidence, scores, the outcome and its reason. | `shared/classic/traces.py`, `ui_web/src/classic/TraceInspector.tsx` | Implemented (`classic-resolution.jsonl` + SQLite + Trace Inspector overlay) |
| **C20** | Verify that the frozen Windows desktop engine (PyInstaller sidecar) can load component wheels downloaded at runtime, including binary dependencies such as `onnxruntime`; otherwise define the fallback (separate installers per combination). | `desktop-shell/`, PyInstaller spec | Proposed — to verify |
| **C21** | One route page frame. A `Page` component in `shell/` renders the `.view` column, the `[data-primary-scroll]` scroller and its `registerPrimaryScroll` registration; every Soundsible and Classic route uses it instead of writing the three by hand. Fixes the Classic entity pages that do not scroll. | `ui_web/src/shell/`, `ui_web/src/routes/`, `ui_web/src/classic/screens/`, `ui_web/src/styles/app.css` | Done. `shell/Page.tsx` (`Page`, `PageView`, `PrimaryScroll`) is the only place that writes `.view`, `data-primary-scroll` and `registerPrimaryScroll`; `ui_web/src/architecture.test.ts` fails when a product writes any of the three. |
| **C22** | Settings sections both products have are defined once. `shell/` exports appearance, accessibility, downloads, devices, about, account and users with their icon, tone and catalogue entry; a product lists only its own sections and the group order. | `ui_web/src/shell/commonSettings.tsx`, `ui_web/src/components/SettingsSections.tsx`, `ui_web/src/classic/classicSettings.tsx` | Done. `shell/commonSettings.tsx` exports `commonSection(id, content?)` and `commonSettingsCatalog(ids)`. |
| **C23** | One web-app definition per app. A descriptor per app (path, HTML entry, manifest, service-worker scope, cache prefix, brand) feeds the Vite inputs, one service-worker source generated per app, one registration function with update detection, and one engine route family that serves `/player/`, `/tv/` and `/classic/` and their "not available" page. Each brand is declared once. | `ui_web/public/{sw,classic-sw}.js`, `ui_web/src/lib/pwa.ts`, `ui_web/src/classic/{pwa,main}.tsx`, `ui_web/{index,classic,tv}.html`, `ui_web/vite.config.js`, `shared/api/__init__.py` | Done. `ui_web/public/web-apps.json` declares the apps; Vite inputs and dev routes, one worker per app from `src/boot/serviceWorker.js`, `registerServiceWorker(path)` in `lib/pwa.ts` and the engine routes (`shared/web_apps.py`) all read it. `/tv/` and `/classic/` share one route family and one unavailable page; `/player/` keeps its own routes (desktop entry with the owner token, legacy aliases, the asset root every app loads from). The Classic brand lives in `classic/brand.ts`. `lib/pwa.ts` had no update detection to share; the review row was wrong on that point. |
| **C24** | Strings live with the code that uses them. Product catalogues in one place per product; keys referenced only by Soundsible code leave the shell catalogue; a test fails when a shell key is referenced by only one product. | `ui_web/src/lib/i18n/{shell,main,tv}/`, `ui_web/src/classic/i18n/` | Done. 291 Soundsible-only keys moved to `main/i18n/`; `lib/i18n.test.ts` fails when a shell key is used by one product only. |
| **C25** | Remove duplicated helpers and types: `formatTime` (`classic/playback.ts`) against `formatDuration`/`clockTime` (`lib/format.ts`); `ComponentsPayload` (`classic/types.ts`) against `StationComponentsResponse` (`shell/ComponentsNotice.tsx`). | `ui_web/src/classic/`, `ui_web/src/lib/format.ts`, `ui_web/src/types/` | Done. `formatDuration` from `lib/format.ts`; the unused `ComponentsPayload` and component calls in `classic/classicApi.ts` removed. |
| **C26** | TV uses the shared layer through declared modules only. What TV and the touch shell both use moves to `design/` or a declared shell export, and `tv/` joins the import-rule tests. | `ui_web/src/tv/`, `ui_web/src/shell/`, `ui_web/src/design/`, `ui_web/src/classic/boundary.test.ts` | Done. TV uses `navigationItemStyles` and `CoverBackdrop` (shell exports) instead of shell CSS modules; `tv/` is a product in `architecture.test.ts`. |
| **C27** | The source layout shows the three packages: shared code, Soundsible, Classic (and TV inside Soundsible), in the frontend and in the engine. Layout decided by S1. Pure moves in their own commit. | `ui_web/src/`, `shared/` | Done. Frontend: `ui_web/src/main/` (Soundsible), `classic/`, `tv/`; shared layer `shell/`, `design/`, `stores/`, `lib/`, `types/`, `styles/`, `boot/`. Engine: Soundsible-only modules in `shared/main/` (69 Python files) (routes in `shared/main/routes/`); `tests/test_package_boundaries.py` checks the three packages. What stays in the base is in C30. |
| **C28** | The engine mounts every product through the component registry. `shared/api/__init__.py` stops registering Soundsible blueprints directly and stops importing `shared.classic` unconditionally; the base imports no product. Then the remaining base→Soundsible edges of [C16_IMPORT_AUDIT.md](C16_IMPORT_AUDIT.md) are inverted. | `shared/api/__init__.py`, `shared/components.py`, `shared/classic/__init__.py` | Done. `shared/main/__init__.py` registers Soundsible like Classic (blueprints, DJ analysis start/stop); `shared.components.register_products` imports each product by name and skips one that is absent. Base→Soundsible edges inverted through `shared/product_hooks.py` (work-scope context, preview-ready, recommendation ranking), `shared/work_scope.py` (request work scope out of `dj/session.py`), `shared/url_utils.assert_safe_http_url` (out of `podcast_rss.py`) and `/api/auth/subsonic` moved to `shared/main/routes/subsonic_access.py`. Two edges remain, listed with reasons in `tests/test_package_boundaries.py`. |
| **C29** | Classic stores on the base database layer, and the Soundsible import through an interface. `ClassicCatalogueStore` and `ClassicLibraryStore` use `shared.database` instead of their own connection, PRAGMA and lock code; "Import from Soundsible" reads through an export the Soundsible package registers in the base instead of opening Soundsible's `library.db`. | `shared/classic/{catalogue,library}.py`, `shared/database.py` | Done. `shared.database.SQLiteFile` (pool, PRAGMAs, foreign keys, lazy `_prepare`) is the base of `DatabaseManager`, `ClassicCatalogueStore` and `ClassicLibraryStore`. Import from Soundsible: decided that the per-account track index (`library.db`, `LibraryStore`) is a base service, so Classic reads it through `user_db(...).load_library_metadata()` and no Soundsible module is involved (see Decisions). |
| **C30** | Soundsible code the base still carries. `player/` (track index manager, favourites, covers) stays in the base because `shared/collection/user_cores.py`, `shared/acquisition/library_intake.py`, the library watcher and `/api/static/cover` build on it; `DatabaseManager` composes Soundsible's discovery, discovery-graph and lyrics stores as mixins, so `shared/db/{discovery,discovery_graph,lyrics}.py` stay in the base; `run.py relay` imports `shared.main.live.relay_cli`. Next: per-product store registration in `shared.database`, then decide whether favourites and covers are base services. | `shared/database.py`, `shared/db/`, `player/`, `shared/collection/user_cores.py`, `tests/test_package_boundaries.py` | Open. Core review (2026-12-08): the modules only Soundsible imports left the base (`saved_entities`, `library_{deltas,incremental,revision,serialization}` to `shared/main/`), Open Opus and Wikidata clients moved to `shared/classic/`, and `shared/db/lyrics.py` no longer imports Soundsible (callers pass the resolver version through `shared.main.lyrics.cached`). `test_package_boundaries.py` now fails when a base module is imported by one product alone. One base→Soundsible edge remains (`run.py relay`). |
| **C31** | Soundsible's player and settings slots style themselves with shell stylesheets. | `ui_web/src/main/components/`, `ui_web/src/shell/` | Done (2026-12-08). No product imports a shell stylesheet; `MAIN_SHELL_STYLESHEETS` is gone from `architecture.test.ts`. The shell gives the queue subtitle slot its typography, suspends the desktop lyrics panel itself (Soundsible's second fallback removed), and exports `deferredPlayerView`, `stageText.{collectionAction,favouriteAction}`, `MonoValue` and the sign-in form parts `SessionForm`, `SessionField`, `SessionInput`, `SessionHint`, `SessionError` (used by `Login`, `Invite` and Android's `AndroidStart`). The DJ cover badge and the Subsonic secret moved to Soundsible's own stylesheets. |
| **C32** | The catalogue starts from the full Open Opus listing, not from a hand-written seed: 220 composers with portraits, periods and dates, 25,199 works with genre and popular/recommended flags. A script builds a committed snapshot; the curated seed (keys, movements, nicknames, MusicBrainz ids) is merged on top of it. Open Opus titles are written like the curated ones: catalogue numbers the usual way (`BWV 1007`, `K. 331`, `Hob. XVI:52`), `No.` and `Op.` capitalised, `B-flat`, and a quoted nickname in parentheses (`Op. 53 (Waldstein)`). | `scripts/build_classic_catalogue.py`, `shared/classic/data/openopus.json.gz`, `shared/classic/{snapshot,seed_data,catalogue}.py`, `tests/test_classic_snapshot.py` | Done. `SNAPSHOT_VERSION` reseeds existing catalogue databases. Live Open Opus requests and the admin "hydrate" route removed. A curated work replaces the Open Opus work that is the same piece: same title, then same catalogue numbers, then the nickname; never a set written as a range ("BWV 846-869") and never one with a different `No.` ("op. 8, nos. 5-12" is not the Four Seasons). |
| **C33** | Movements of a work the catalogue does not list are taken from its releases: the track runs that most Deezer releases agree on, each position titled by majority. Shown with a notice that says where they come from, and inferred again when the listener presses "Search again". | `shared/classic/interpretations.py` (`infer_movements_from_releases`), `ui_web/src/classic/screens/Work.tsx` | Done. Persisted with `movements_source = "recordings"`. |
| **C34** | Classic screens are built from the shared entity and list primitives and from one set of Classic rows, menus and actions, so every work, recording, composer and performer behaves the same on every screen: `EntityPage`/`EntityHero` for composer, work, recording, performer and playlist pages; `MediaRow` rows that show what is playing and what is being looked for; one context menu per entity; a save toggle on every page; `LoadFailed` for every failed load (shared with Soundsible). | `ui_web/src/classic/{components,actions,library,playback,labels}.ts(x)`, `ui_web/src/classic/screens/`, `ui_web/src/shell/{EntityPage,EmptyState}.tsx` | Done. Adds the playlist page (`/playlist/:id`), programme playback (essential works, a composer's essentials), periods and a chronological order on Composers, a paged and genre-filtered list of a composer's works, and Classic library state in one store with optimistic saves. |
| **C35** | Deezer credits some historical composers as performers on the releases that play their music (Carl Friedrich Abel and Tobias Hume on an ECM Bach release). Classic drops credited names that are composers in its catalogue, but these two are not in Open Opus, so they still show as performers. | `shared/classic/interpretations.py` | Open. Needs a composer list beyond Open Opus (MusicBrainz composer relationships or Wikidata occupation). |
| **C36** | Arrangements are listed as recordings of the original: Leslie Howard's recording of Liszt's piano transcription appears among the recordings of Beethoven's Symphony No. 5, with nothing that says it is for piano. | `shared/classic/interpretations.py` | Open. Detect the arranger (Deezer contributors, MusicBrainz `arrangement` relationships) and show arrangements apart, labelled. |
| **C37** | Both apps on one browser share the device's playback state: after a Classic recording, Soundsible's mini player shows "II. Allemande — Mstislav Rostropovich" without the work. | `ui_web/src/stores/`, `shared/` playback state | Open. Decide whether each product keeps its own last playback state, or Soundsible shows a Classic item with its work. See the [remote control handoff](../remote/HANDOFF.md). |
| **C38** | Saving uses the controls Soundsible uses, as shared primitives. `design/HoldingButton` is the ＋/⬇/ring/✓ ladder with the state names supplied by the product; `design/BookmarkButton` is the entity pin. Soundsible's songs, episodes and entity bookmarks and Classic's recordings, works, composers and performers all render them. `MediaRow` has a `holding` slot beside its menu. | `ui_web/src/design/{HoldingButton,BookmarkButton,MediaRow}.tsx`, `ui_web/src/main/components/{CollectionButton,CollectionControl}.tsx`, `ui_web/src/classic/components.tsx` | Done |
| **C39** | A recording is saved where it is seen: ＋ on each recording row of a work page, on the recording page and in Now Playing; ✓ once saved, and for recordings that are the listener's own files. Now Playing's "…" opens the same recording menu as the rows (save, playlist, details, work, composer, performers). Before this, Now Playing offered no way to save and the work page offered none per recording. | `ui_web/src/classic/{components,actions,classicPlayer,playback}.tsx`, `ui_web/src/classic/screens/` | Done |
| **C40** | The library shows saved items as the catalogue describes them now: works, recordings, playlist items and history read their work from the catalogue in the current title language (`hydrate_library_snapshot`), and the shelf reloads when the language or the original-titles setting changes. Imported recordings keep a four-digit year and no longer carry "Local Soundsible Library" as their label. | `shared/classic/{library,routes}.py`, `ui_web/src/classic/{library,api}.ts` | Done |
| **C41** | Tab bar labels fit by the longest word any tab shows, one size for the whole bar, so "Compositores" shrinks instead of breaking mid-word on a narrow phone. Shared with Soundsible. | `ui_web/src/shell/{TabBar,NavigationItemContent}.tsx`, `ui_web/src/shell/NavigationMenu.module.css` | Done |
| **C42** | Downloading a Classic recording for offline listening. The holding ladder has a ⬇ step for this; Classic goes from ＋ to ✓ because a saved recording has no file. A recording can span several releases (Q2 choices), so a download is a set of files per work, not one track. | `shared/classic/`, `ui_web/src/classic/components.tsx` | Open. Waits on Q16. |
| **C43** | Data the screens show raw: keys and instrumentation are English whatever the app language ("E-flat major", "Piano, orchestra"); performers of imported recordings are the uploader names from the track tags ("olla-vogala"); Open Opus works carry no year. | `shared/classic/catalogue.py`, `shared/classic/library.py` | Open |
| **C44** | The web player runtime is Soundsible's, with Classic plugged in. `stores/index.ts` composes one runtime from transport, queue, session, runtime and remote together with Soundsible's DJ (`stores/dj.ts`), Autoplay runway, podcasts, library, collection and playlists; `stores/core.ts` state carries DJ and podcast fields, and transport, queue and session take DJ and podcast ports. Classic loads that runtime, so its web app downloads 24 Soundsible-only modules (222 KB of source; measured on the built chunk graph, see **Core review**), against the isolation decision. Classic calls only queue and transport actions. | `ui_web/src/stores/{index,core,transport,queue,session,runtime}.ts`, `ui_web/src/stores/{dj,runway,podcasts,library,collection,playlists}.ts`, `ui_web/scripts/check-chunks.mjs` | Open. Split into a base runtime (transport, queue, session, runtime, remote) whose optional ports a product fills: Soundsible registers DJ, runway, podcasts and its library stores; Classic registers none. Then add those modules to `CLASSIC_FORBIDDEN` in `check-chunks.mjs`. Needs device testing of playback on web and Android; do it before Classic grows its own playback features. |
| **C45** | One track → work identification for every place Classic recognises music (import, the Deezer search behind interpretations, the releases movements are read from). A study on 2026-12-08 found a Shostakovich upload (`Shostakovich - Piano Concerto No. 2: II. Andante`, uploader `imusiciki`) imported as Guarnieri's *Piano Concerto No. 2*, whose page then showed Rachmaninoff's movements and played Brahms. Causes: the import never read a composer from the title and took the uploader as the artist; it took candidates from the search screen's ranking, which cut 4,144 matches to the 600 most popular and dropped Shostakovich's Op. 102; `score_track_for_work` asked "is this track compatible with work W?" one work at a time and accepted ordinal + form + title words (0.80 ≥ 0.70) with no composer, so every second piano concerto fit; the interpretations of the Guarnieri work were 18 releases of which one was Guarnieri; movements were voted from them, and Rachmaninoff releases outnumbered it. Now `shared/identification.py` (base) holds the observation, credited-name index and decision, and `shared/classic/identification.py` the work's dimensions: each candidate agrees, conflicts or cannot tell per dimension; one conflict removes it; the work is the only candidate whose agreements no other's contain; candidates come from the composers a track names, or with none from its catalogue number, nickname or form, never from popularity; a catalogue system conflicts with works of composers it does not number (read from the catalogue). Imported recordings, interpretations and inferred movements carry `IDENTIFICATION_VERSION` and are decided again when it changes; deciding an import again replaces only its recordings: the new work is saved only where the old one was still in the library, the old work leaves only if the import saved it and no recording is left on it, and works the listener removed stay removed. C0 corpus: 22 of 22 tracks with a work named correctly, 3 of 3 without one left unnamed, movements 100 %; the pre-C45 import matcher named 3 of those 25 as the wrong work. | `shared/identification.py`, `shared/classic/identification.py`, `shared/classic/{library,interpretations,catalogue,routes,corpus}.py`, `scripts/classic_corpus_eval.py`, `tests/test_identification.py`, `tests/test_classic_identification.py` | Implemented. Soundsible's matching moved onto the shared decision in C47, and `music_identity.fold_music_text` now reads `text_utils.match_tokens`. Open: a title naming only another composer inside the work's own title (*Variations on a Theme by Joseph Haydn* with no Brahms anywhere) is left ambiguous; coupling releases whose tracks name no composer (an album crediting Marcello, Telemann and Handel) are left unnamed. |
| **C46** | A work's recordings listed first as "complete, audio found" failed to play. An LPO release of Tchaikovsky's Fifth was matched to a twelve-CD compilation (*Calendar of Classics*): `optimal_track_assignment` paired each release track with an upload by a weighted score (60 % running time, 40 % title words) and a Hungarian assignment, so movement II was paired with Dvořák's *Largo* on running time alone and the recording was marked found. The list's order was computed in the client (`rankRecordings`) from a status that was only known after the listener had pressed play. Now each release track is paired with the upload that *is* it (`identification.assign`) on work (`WorkIdentifier.relate`), movement, running time (`SAME_AUDIO`) and title; running time alone never pairs; a partial match keeps only verified pairs. `shared/classic/audio.py` holds one audio state per recording (unknown, checking, playable, partial, unresolved): the engine orders the list by it and checks the first complete recordings in the background; the client shows that order and asks again while anything is "checking". Automatic matches carry `AUDIO_MATCH_VERSION` and older ones are found again; a listener's choice is kept. | `shared/identification.py`, `shared/classic/{resolver,audio,catalogue,interpretations,routes,corpus}.py`, `ui_web/src/classic/{playback.ts,screens/Work.tsx,labels.ts}` | Implemented. C0 album cases 4 of 4, the compilation case paired 0 tracks. |
| **C47** | Soundsible decided by weights, each matcher its own way: `resolution_confidence.score_candidate` summed title overlap, artist, duration bands and penalties; `migration/match.track_match_score` summed weighted `SequenceMatcher` ratios; `lyrics._candidate_score` and `_screen_hit` did the same with their own thresholds; `artist_title_orientation` compared token overlaps with a margin; `catalog_reconciliation.recording_match`, `routes/catalog._resolve_album_deezer_id` and Classic's reissue merging each wrote their own rule. Three lists of version markers disagreed (`music_identity.VERSION_TOKENS`, `resolution_confidence._VERSION_MARKERS`, `lyrics._VERSION_TOKENS`). Now every one of them builds comparisons and calls `identification.decide` (or `Scale.grade`) on a declared `Scale`: the levels an answer can have, the agreements each needs and the conflicts it tolerates (see **Recognising music** in `docs/internal/ARCHITECTURE.md`). Text is read once, in `music_identity` (`song_title_words`, `plain_words`, `artist_name_words`, `version_markers`) over `text_utils` (`match_tokens`, `strip_featuring`, `strip_brackets`). Levels keep the stored 0–1 values, so cached resolutions, migration jobs and `classify_confidence` read the same. | `shared/identification.py`, `shared/music_identity.py`, `shared/text_utils.py`, `shared/resolution_confidence.py`, `shared/main/lyrics.py`, `shared/main/migration/match.py`, `shared/main/catalog/reconciliation.py`, `shared/main/routes/catalog.py`, `shared/artist_title_orientation.py`, `shared/classic/{identification,resolver,interpretations}.py`, `scripts/benchmark_lyrics_providers.py` | Implemented. On the 2,271 cached YouTube resolutions of the maintainer's instance, against `main`: 1,903 keep their upload; most of the 368 that change move from a remix, live, extended or lyrics upload to the studio recording; 566 medium → high, 62 high → medium (about 40 "Release - Topic" uploads with no artist anywhere), 7 high → low. Against the per-matcher version that came before the single decision, 92 change: 47 take an upload whose running time agrees over an official one whose running time does not, 31 take an exact title over an unmarked other version ("G-Mix", "Drumless Edition", "From the Basement", "432 Hz", "Towel Girl" for "Towel Boy"). Lyrics were not re-measured: the instance caches only the chosen lyrics. Not on the decision: `deezer_catalog.select_artist_matches` (an exact-name lookup ordered by fans) and `classic/snapshot._match_curated_work` (runs when the catalogue file is built; exact keys in a fixed order, first match wins). |

## Open decisions

Questions for the maintainer. Answer here, then move the answer to
**Decisions**.

| ID | Question | Options considered |
| --- | --- | --- |
| Q16 | Should a saved Classic recording be downloadable for offline listening (C42)? | (a) No: Classic saves references only and plays online. (b) Yes, per recording: download every release the chosen interpretation plays from, dedupe with Soundsible's files on disk, and show ⬇ and the ring between ＋ and ✓. (c) Yes, per work: download the listener's preferred interpretation of each saved work. |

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
| 2026-12-07 | Soundsible Classic uses the Soundsible application shell and visual style: the same layout, navigation chrome, mini player, Now Playing, queue, sheets, sign-in, settings shell, design primitives, tokens and themes, as code both web apps import (`ui_web/src/shell/`, `ui_web/src/design/`). What differs between the products is the information architecture and the domain screens. Supersedes the separate-shell row of **Layers** and the import rule that forbade Classic any import from `ui_web/src/components/`. | Maintainer decision after the first implementation wrote a second shell, player bar, Now Playing, sign-in and settings and its own visual style (gold palette, Georgia serif, about 690 lines of CSS in `classic.module.css`), using only `Button` and `Control` from `design/`. Classic is separated by the structure of its data, not by its look (Q5 discussion). The earlier wording of this handoff made the duplication unavoidable: it marked the shell as separate and forbade importing `components/`, where the shell lives. |
| 2026-12-07 | Source layout A (S1): one folder per package. Frontend: `ui_web/src/main/` (Soundsible), `ui_web/src/classic/`, `ui_web/src/tv/`; the shared layer is `shell/`, `design/`, `stores/`, `lib/`, `types/`, `styles/`, `boot/`. Engine: `shared/` is the base, `shared/main/` Soundsible, `shared/classic/` Classic. | Maintainer decision. |
| 2026-12-07 | Tests that guard the shared layer apply to every product: no Classic-only scroll test; `architecture.test.ts` makes the page frame a shell-only concern for all products. | Maintainer request: Classic is built from the base UI, so what works there works in Classic. |
| 2026-12-07 | The per-account track index (`library.db`, `LibraryStore`, `player/library.py`) is a base service: downloads, the library scan and the user cores write it. Classic's "Import from Soundsible" reads it through the base (`user_db(...).load_library_metadata()`). | C29: no Soundsible module is involved, so no export hook is needed. Revisit with C30. |
| 2026-12-07 | Open Opus is the starting catalogue, shipped as a committed snapshot (`shared/classic/data/openopus.json.gz`, 440 KB, CC0) and merged with the curated seed; MusicBrainz stays the live fallback and the source of movement trees (Q1). Periods are Open Opus's. | The hand-written seed had 30 composers; a listener could not browse a period or find most works. Open Opus has no identifiers in its dump, so the script reads its listing endpoints; no request reaches Open Opus at run time. |
| 2026-12-07 | When the catalogue lists no movements, Classic shows the ones its recordings agree on and says so on the work page. | Without movements a work cannot be played from a movement or checked against a release. The "never lie" principle: inferred data is labelled as inferred. Majority by position, not the first release, because single releases reorder or rename tracks. |
| 2026-12-07 | Classic's library state lives in one store (`classic/library.ts`) that every screen and menu reads; saves and removals update it at once and roll back on failure. "Import from Soundsible" moved to Settings. | Saved state differed between the library page, the entity pages and the menus, and each screen fetched the library itself. Import is a one-off action, not a shelf. |
| 2026-12-07 | Strings with a count have a `…One` form chosen with `Intl.PluralRules` (`ct()` in `classic/i18n.ts`). | "1 recordings" on a performer page. French uses the singular for 0. |
| 2026-12-08 | Classic saves with Soundsible's two controls, moved to `design/`: a playable item (a recording) has the holding ladder, an entity (work, composer, performer) has the pin. Neither product keeps its own copy. | Maintainer: Classic is finished by unifying what is not yet shared, not by building it separately. The ladder and the pin were Soundsible components, so Classic had drawn its own toggle. |
| 2026-12-08 | A recording's control is named apart from its work's: "Save recording to library" / "Recording in your library", against the work's "Save to library". | A work page showed the work's pin and one ＋ per recording, all named "Save to library"; a screen reader read them as identical buttons. |
| 2026-12-08 | The saved library is shown from the catalogue, not from the copy stored at save time; the stored copy is kept only where the catalogue no longer knows the work. | Saved titles stayed in the language of the moment they were saved, imported works had no year, and recordings saved without their work could not say what they recorded. |
| 2026-12-08 | A track is identified by asking which work it is among every work it could be, never whether it fits one work on its own. Dimensions agree, conflict or cannot tell; nothing is weighted. A composer and a form name a kind of piece, not a work; without a composer, only a catalogue number, a nickname or a MusicBrainz work names one. The primitives that do not depend on what is compared live in the base (`shared/identification.py`) for Soundsible to use too. | Maintainer request after the Guarnieri study (C45): one shared structure for Soundsible and Classic, with the right behaviour following from it instead of a patch per case. Scores with thresholds let one title fit thirty works. |
| 2026-12-08 | The engine owns a recording's audio state and the order a work's recordings are listed in; the client shows both and computes neither. A release track is paired with an upload only when the upload is that track on more than its running time. | The order was computed in the client from a status known only after playing, so "found" recordings failed when pressed. Running times of two different pieces often fall within a few seconds of each other on a compilation. |
| 2026-12-08 | Every place either product recognises music calls one decision (`identification.decide`) on a declared `Scale`; none keeps a rule of its own. A level names the agreements that earn it and the conflicts that only lower a candidate to it; the surest level any candidate earns sets which conflicts rule the others out. Text is read in one place (`music_identity`), with one list of version markers. Stored 0–1 confidences stay, as the value of each level. | Maintainer request (C47): shared primitives under every platform and screen, so a wrong case is fixed where it comes from instead of with a patch in one caller. The first version of this rework still had five decision functions, and a fix in one did not reach the others. Keeping the stored values leaves cached resolutions and migration jobs readable without a migration. |

## Structural review

Review of PR #611 at `aa435711` after the first listening test, to check that
Soundsible, Soundsible Classic and Soundsible TV share everything they can and
that the structure holds up for long-term maintenance. Measured 2026-12-07.

### Frontend

| Finding | Evidence | Item |
| --- | --- | --- |
| Classic composer, performer, work and recording pages do not scroll, with the mouse wheel or by touch. | `Composer.tsx`, `Performer.tsx`, `Work.tsx` and `Recording.tsx` render `entityLayout.page` with `data-primary-scroll` but without the `<div class="view">` wrapper that every Soundsible route has. The page grows to its content (2,830 px inside a 711 px outlet on `chromium-mobile`, 2,441 px in 699 px on `chromium-desktop`), so it never overflows, and `overscroll-behavior-y: contain` on `[data-primary-scroll]` (`styles/app.css`) stops the wheel and touch scroll from passing to the shell outlet. Setting `scrollTop` on the outlet by script works; the wheel moves neither element. | C21 |
| Every route writes its page frame by hand. | 23 files call `registerPrimaryScroll`, 30 places set `data-primary-scroll`. Nothing checks that a new route gets all three parts, which is how four Classic screens missed one. | C21 |
| Classic redefines the settings sections both products have. | `classic/classicSettings.tsx` declares appearance, accessibility, downloads, devices, about, account and users again, with their own SVG icons and tones, as `components/SettingsSections.tsx` does for Soundsible. Only the content components are shared (`shell/commonSettings.tsx`). | C22 |
| Each web app is set up by copying another. | `public/classic-sw.js` is `public/sw.js` with other constants and has already diverged (no legacy-cache cleanup, a different rule for shared static files). `classic/pwa.ts` is a reduced copy of `lib/pwa.ts` without update detection. `classic.html` is a copy of `index.html`. The Classic brand is declared twice (`classic/main.tsx` and `classic/classicProduct.tsx`). | C23 |
| Soundsible strings ship in Classic. | Of 932 keys in the shared shell catalogue (`lib/i18n/shell/en.ts`), 263 are referenced only by Soundsible code (`components/`, `routes/`, `mobile/`, `pages/`), among them the whole `android.*` group. Product catalogues live in two places: `lib/i18n/{main,tv}/` and `classic/i18n/`. | C24 |
| Duplicated helpers and types. | `formatTime` in `classic/playback.ts` repeats `clockTime` in `lib/format.ts`. `ComponentsPayload` in `classic/types.ts` and `StationComponentsResponse` in `shell/ComponentsNotice.tsx` describe the same `/api/components` response. | C25 |
| TV reaches into shell internals. | `tv/` imports `shell/NavigationMenu.module.css`, `shell/StageBackdrop.module.css`, `CollectionRows` from `shell/CollectionView`, `BrandIcon` and `NavigationItemContent`. No import test covers `tv/`. | C26 |
| The folder a file is in does not say which product it belongs to. | Soundsible's code sits at the root of `ui_web/src/` (`routes/`, `components/`, `app.tsx`, `main.tsx`, `AuthenticatedPlayer.tsx`, `mobile/`, `pages/`) next to the shared layer; Classic and TV have their own folders. | C27 |

### Engine

| Finding | Evidence | Item |
| --- | --- | --- |
| Only Classic is mounted through the component registry. | `shared/api/__init__.py` registers 19 Soundsible blueprints directly and imports `shared.classic` unconditionally (`from shared.classic import register_classic_component`). Once `soundsible-classic` is a separate package that is not installed, that import fails and the engine does not start. | C28 |
| The base still depends on Soundsible. | 27 base→Soundsible import edges, measured with an AST import graph over `shared/` and `player/` (the 55 of [C16_IMPORT_AUDIT.md](C16_IMPORT_AUDIT.md) counted the Soundsible library modules as Soundsible). | C28 |
| Classic has its own database plumbing. | `ClassicCatalogueStore` (`shared/classic/catalogue.py`) and `ClassicLibraryStore` (`shared/classic/library.py`) each open `sqlite3` connections and set `busy_timeout`, WAL and `synchronous` themselves, beside `shared.database.DatabaseManager` and its `ConnectionPool`. | C29 |
| Classic reads Soundsible's store directly. | "Import from Soundsible" (`shared/classic/library.py`) opens the Soundsible `library.db` through `shared.database.user_db`. | C29 |
| Web-app serving is written three times. | `/player/`, `/tv/` and `/classic/` each have their own Flask handlers and their own "not available" HTML in `shared/api/__init__.py`. | C23 |

### Order inside PR #611

1. C21 (fixes the reported scroll failure) with a browser spec that scrolls
   every Classic route on both Chromium profiles.
2. C25, C22, C24: duplicates removed, no layout change.
3. C23: one web-app definition, frontend and engine.
4. C28 and C29: engine mounting and Classic stores.
5. C27 after S1, as commits of pure moves, then C26 with the import tests
   extended to the final layout.

## Core review

End-to-end review of the shared core (engine base, `ui_web/src/{lib,stores,design,shell}`)
before work on the Classic listening experience. Measured 2026-12-08 on `main`
at `ae9e9f5a`, with an import graph of every module (static, dynamic and
type-only imports; engine imports through `ast`) and the built
`dist/.vite/chunk-graph.json` of 2026-12-07.

| Finding | Evidence | Item |
| --- | --- | --- |
| Classic's web app carries Soundsible's player features. | Classic's reachable chunks contain `stores/{dj,runway,podcasts,library,collection,playlists}`, `lib/dj{Cue,Errand,Evidence,EvidenceRecorder,Rates,Route,Transition}`, `lib/{discover,discoveryEvents,discoveryFeedStore,searchDiscovery,queueDiscovery,generatedQueue,listeningLearning,liveHandoff,podcastArtwork,podcastProgress,podcastCountry}`: 24 modules, 222 KB of source. 19 sit in one shared chunk of 86 modules (75 KB gzip) that Classic's player loads; 5 in their own lazy chunks. `check-chunks.mjs` only forbids `src/main/` and `src/tv/`, so it does not see them. | C44 |
| Engine modules in the base that one product alone imports. | `player/saved_entities.py`, `shared/api/library_{deltas,incremental,revision,serialization}.py` (Soundsible); `shared/providers/{openopus,wikidata}.py` (Classic). | C30, done |
| The base lyrics store imported Soundsible's resolver version. | `shared/db/lyrics.py` → `shared.main.lyrics.RESOLVER_SOURCE`. | C30, done |
| Shell stylesheets imported by Soundsible. | The seven edges of C31. | C31, done |
| Platform modules that one product alone imports. | `lib/afterPaint.ts`, `lib/pullToRefresh.ts` (Soundsible); `lib/titleFit.ts` used only by a test. | Done: moved to `main/lib/`, `titleFit` deleted. `architecture.test.ts` now fails when a `lib/` or `stores/` module is imported by one product alone. |
| Repeated markup and dead code. | Five hand-written "could not load" wells beside `LoadFailed` (`AsyncPage`, `PlayOnDeviceSheet`, `UsersPanel`, `Downloads`, `PodcastShow`); `main/components/Button.tsx`, a re-export of `design/Button`; unused exports `TextField` (with its CSS), `pageLayout`, `gridSlotClass`, `hiddenSlotClass`, `scrollingFastClass`, `podcastShowInfo`, `programCover`, `SortMode`, `ScrobblingController`, `TvRemoteCommand`. | Done |

Not changed, on purpose: `design/{Notice,Tag,Stack}` and `shell/EntityPage.tsx`
are used by Classic alone and `design/EntityIdentity.tsx` by TV alone; they
are design primitives and shell parts meant for every product, not product
code.

## Current gaps in Soundsible

Facts from the code at `b336a6d6`:

| Gap | Where | Effect on classical listening |
| --- | --- | --- |
| No composer, work or movement concept. | `Track` in `shared/collection/models.py`; `shared/media/audio_files.py` reads no `COMPOSER`, `WORK`, `MOVEMENTNAME` or `MOVEMENT` tags. | No browsing by composer or work, even for files tagged by Picard. |
| Each movement is resolved to YouTube on its own from `(artist, title)`. | `resolve_upload()` in `shared/catalog_resolution.py`. | A four-movement symphony costs four searches, and each can pick a different performance. |
| Album levelling applies only when the queue context is `album`, shuffle is off and every track is measured. | `levelFor()` in `ui_web/src/lib/loudness.ts`. | Measured movements played from a playlist or Autoplay get per-track gains, so a quiet slow movement is raised against a loud finale. Unmeasured streams all get the same fixed cut, which preserves dynamics. |
| No gapless playback outside DJ mode. | Nothing outside `shared/main/dj/` mentions it. | Attacca transitions (Beethoven 5, III→IV) are interrupted. |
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
the regular player's screens. The Classic web app follows the same pattern
for its entry: its own HTML entry at `/classic/`, its own installable manifest
and service worker, sharing code at build time. It does not follow TV in having
its own shell: TV has one because it is driven by a remote control from a
distance, while Classic runs on the same phones, browsers and desktops as
Soundsible, so it uses the Soundsible shell (C12).

### Layers

| Layer | Shared or separate | Content |
| --- | --- | --- |
| Engine process, accounts, sessions, pairing, devices, remote control, Socket.IO | Base (`soundsible-base`) | One station, one login, one device list for both products. Live moves to `soundsible-main` (C16). |
| Audio acquisition and playback infrastructure | Base | YouTube candidates and stream extraction (`shared/catalog_resolution.py`, `shared/media/preview_streams.py`, `shared/media/preview_cache.py`), downloads and the content-addressed audio pool, loudness measurement, scrobbling, Android Media3 and offline copies. |
| Web player runtime | Shared at build time, extended | `ui_web/src/stores/` (transport, queue, runtime, remote commands), `ui_web/src/lib/audio.ts`, loudness rules. Extended once for both experiences: playback units (C1), gapless (C2), unit-level gain (C3). |
| Providers | Base, extended | `shared/providers/deezer.py`, `shared/providers/musicbrainz.py` (work, recording and ISRC lookups added). The Open Opus and Wikidata clients only Classic uses live in `shared/classic/`. |
| Domain model and catalogue | Separate | `shared/classic/`: composers, work trees, recordings with performer roles, releases, title and catalogue-number parsing, recording grouping, release-to-album matching. Instance store for the catalogue and interpretation cache; a separate per-account store for the Classic library. |
| API | Separate | `/api/classic/*`, present only when the Classic package is installed (C16). The regular `/api/catalog/*` contract does not change. |
| Application shell and chrome | Shared, configured per product | `ui_web/src/shell/` (C12): mobile and desktop layout, sidebar, tab bar, app bar, mini player and Omni bar, Now Playing, queue, device and connect sheets, sign-in, action menus, toasts, update and connection notices, the settings shell and the settings sections both products have (account, appearance, display, downloads, scrobbling, users, devices, components, about). Each product passes its navigation, routes, settings sections, Now Playing presentation, brand, and optional slots for features only it has. |
| Information architecture and domain screens | Separate | Soundsible: `ui_web/src/routes/` and its own `components/`. Classic: `ui_web/src/classic/`: home, composer, work, recording and performer pages, library, search, its settings sections and its Now Playing presentation, in its own chunks. |
| Design system and visual style | Shared | `ui_web/src/design/` primitives (buttons, controls, rows, media rows and cards, rails, sections, artwork, skeletons, chips), `ui_web/src/styles/tokens.css`, themes, typefaces and the listener's appearance settings. Classic has no palette, typeface or component styling of its own. A need the primitives do not cover is added to `design/` for both products. |
| Strings | Shared shell catalogue, separate product catalogues | Strings of the shared shell in one catalogue both apps load; Soundsible-only and Classic-only strings in their own catalogues, loaded by their entry through the same `t()`, so neither app ships the other's strings and Classic strings do not count against the regular shell's `ui_build` gzip ceiling. |

### Import rule

- `ui_web/src/shell/` holds the shell and chrome both products use. It may
  import `design/`, `stores/`, `lib/` and `types/`, and never `components/`,
  `routes/`, `classic/` or `tv/`.
- `ui_web/src/classic/**` may import `shell/`, `design/`, `stores/`, `lib/`
  and `types/`, and never `components/` or `routes/`, which become
  Soundsible-only.
- Soundsible (`app.tsx`, `main.tsx`, `routes/`, `components/`) imports
  `shell/` and never `classic/`.
- The platform (`stores/`, `lib/`, `design/`, `types/`) imports none of
  `shell/`, `components/`, `routes/`, `classic/` or `tv/`.
- A feature only one product has (DJ errand banner, Live bridge, lyrics,
  podcasts, Classic resolution choices) reaches the shell only through that
  product's configuration, usually as a lazy import, so a static import in
  `shell/` never puts one product's feature in the other's bundle.
- With two Vite inputs, Rollup puts modules both entries import into shared
  chunks. Each app downloads only the chunks its entry reaches, and on the
  same origin someone who uses both downloads a shared chunk once.
- When a component that `shell/` needs imports a Soundsible-only module, the
  Soundsible-only part is split out first: as a configuration slot, or kept in
  `components/` around a shared core.
- C12 turns this into tests: an import-graph test over `src/`, and a check of
  the built chunk graph that the Classic entry reaches no module under
  `components/` or `routes/` and the regular entry none under `classic/`.

### Keeping both experiences in parallel

- One repository, one base, one CI. A change to a shared layer runs the
  tests and browser specs of every shell that uses it, so drift shows up in
  the pull request that causes it.
- Shared behaviour is specified once: the playback-unit semantics go in the
  [playback queue contract](../PLAYBACK_QUEUE_CONTRACT.md), not in each shell.
- Each product owns its domain screens outright. The shell is shared and
  receives product configuration; it never checks which product it runs in
  (no "if classical" branches).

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
| Shared shell (C12) | Included; no Classic configuration, screens or strings | Included; no Soundsible screens, product slots or strings | Shared chunks downloaded once per origin |

Remaining costs: the base, which every installation needs; the shared
player features C1–C3 and the shared shell; and, until C16 lands, the Soundsible features inside a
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

Since C32 the starting catalogue is the Open Opus snapshot built by
`scripts/build_classic_catalogue.py`, committed in the repository rather than
published as a release asset; the MusicBrainz dump snapshot described above
is not built yet.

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
4. **Classic web app.** C12 first: move the shell into `ui_web/src/shell/`
   with a product configuration, split the string catalogue, and port
   Soundsible onto it with no visible change (its unit tests and full browser
   suite are the check). Then C13, the entry at `/classic/` mounting the same
   shell with Classic's configuration; C6 screens; and the shared player
   features C1–C3.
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

- **2026-12-07** — Implemented the first end-to-end testable version of Soundsible Classic (`C0`–`C14`, `C16` component registry + AST import audit, `C17` API/UI component management, `C19` JSONL + SQLite + UI trace inspector): isolated catalogue (`classic_catalogue.db`) and per-user library (`classic_library.db`) with read-only Soundsible import, C4 tag extraction, C5 MusicBrainz/Open Opus/Q3 title layer, C7 Deezer interpretation grouping and reissue merging, C8 whole-release YouTube Music Hungarian matcher + all six Q2 listener choices, standalone `/classic/` PWA and Solid shell, C1/C2/C3 web playback-unit runtime, and C12/C14 boundaries. Committed fixture baseline [C0_BASELINE.md](C0_BASELINE.md) and AST boundary audit [C16_IMPORT_AUDIT.md](C16_IMPORT_AUDIT.md). Physical `soundsible-main` wheel split (`C16`), native mobile binaries (`C15`), sung texts (`C18`), and Windows PyInstaller component verification (`C20`) remain for follow-up PRs.

- **2026-12-07** — Shared-shell correction: the first Classic UI duplicated the shell and invented its own visual style. Rewrote **Layers**, **Import rule**, **Keeping both experiences in parallel**, **Isolation**, C6, C12 and step 4 of **Implementation order**; added the shared-shell decision. C6 and C12 back to Rework.
- **2026-12-07** — Completed the shared-shell C12 extraction (`ui_web/src/shell/` with `ShellProductConfig`, `bootstrap.tsx`, `commonSettings.tsx`, split string catalogs `shell`/`main`/`tv`/`classic` across `en`/`es`/`fr`/`zh`) and rebuilt Classic (`C6`, `C14`, `C17`, `C19`) strictly on top of shared shell and `ui_web/src/design/` primitives (adding `Notice` and `Tag`) with zero bespoke CSS or raw HTML controls under `ui_web/src/classic/`. Added static boundary enforcement (`boundary.test.ts`), Rollup `.vite/chunk-graph.json` emission and `check-chunks.mjs` isolation verification wired into `check-payload.mjs`, and shared-shell Playwright E2E coverage (`classic.spec.ts` passing desktop & mobile + Axe WCAG AA alongside the full Chromium browser suite).
- **2026-12-07** — Addressed PR #611 UI & shell alignment review feedback: eliminated all 63 JSX `style=` attributes from `ui_web/src/classic/` via shared `ui_web/src/design/{Stack,ListRow.index}` primitives and token-only Classic CSS modules (`classicPlayer.module.css`, `TraceInspector.module.css`, `ResolutionChoicesPanel.module.css`, `ClassicScreens.module.css`), enforced AST `inlineStyleDebt` in `scripts/check-design.mjs` and PostCSS/AST CSS rules in `boundary.test.ts`, deduplicated catalogue numbers and movement prefixes via normalized `formatClassicWorkLine` and `formatMovementTitle` (with unit tests in `playbackUnits.test.ts`) and removed redundant queue track numbers, aligned Now Playing stage typography (`Plus Jakarta Sans` + `NowPlaying.module.css` classes `.title`, `.byline`, `.actBtn`), reused shared `CommonVolumeLevelingRow` (`settings.volumeLeveling`) and canonical Settings group keys in `classicSettings.tsx`, and removed renamed theme labels and Home promotional copy across all four `classic/i18n` locales.
- **2026-12-07** — Addressed second PR #611 review findings: aligned `Work` and `Recording` movement lists to Soundsible's album tracklist pattern via `splitMovementLabel`, `ListRow.titleBadge` (placing `attacca` adjacent to the movement title), tabular right-aligned index column and right-aligned duration; rebuilt `Work` interpretations on shared `MediaRow` with `primaryAction` Play, row tap opening `Recording`, and `openActionMenu` overflow actions (`Play work next`, `Add work to queue`, `Inspect recording`); grouped Now Playing queue sections by work title and delegated single-work empty queues to shared `nowPlaying.queueEmpty`; switched empty OmniBar copy to `nowPlaying.nothingPlaying` and verified Socket.IO `state.online` handshake in `classic.spec.ts`; removed duplicate Search/Import header buttons on `Home` (adding an Import CTA inside `Library`'s empty works state); removed the repeated `Catalogue & Display` Settings group heading; and refreshed PR screenshots with real `Artwork` fallbacks and online state.
- **2026-12-07** — Structural review after the first listening test (scroll failure on Classic entity pages). Added **Structural review** with measured findings, items C21–C29 and open decision S1 (source layout). Root cause of the scroll failure: four Classic screens lack the `.view` wrapper, and `overscroll-behavior-y: contain` stops the scroll from reaching the shell outlet.
- **2026-12-07** — Implemented the structural review in PR #611 with layout A: C21 (`shell/Page.tsx`, fixes the Classic entity pages that did not scroll), C22, C24, C25, C26, C23 (`public/web-apps.json`), C27 (frontend under `src/main/`, engine under `shared/main/`), C28 (component registry mounts Soundsible; `shared/product_hooks.py`; `tests/test_package_boundaries.py`) and C29 (`shared.database.SQLiteFile`). Opened C30 (Soundsible code the base still carries) and C31 (shell stylesheets Soundsible's slots import).
- **2026-12-07** — Product and data pass in PR #611 (C32–C37). Catalogue from the Open Opus snapshot merged with the curated seed, with tidied catalogue numbers (C32). Movements inferred from releases by majority, with a provenance notice, inferred again on "Search again" (C33); checked live on Bach's Cello Suite No. 1 (BWV 1007): six movements in order, Rostropovich played from "I. Prélude". Every Classic screen rewritten on `EntityPage`, `MediaRow`, `Rail` and `Section` with shared Classic rows, menus and actions, a library store and a playlist page (C34). `LoadFailed` replaces seven copies of the retry block in Soundsible and Classic. Home: continue listening, essential works with Play and Radio, periods, composers to start with. Composers: period chips and chronological order. Composer: essentials and all works by genre, paged. Search: example queries and a second, live search when the catalogue finds fewer than three works. Curated works now replace only the Open Opus entry for the same piece; two wrong merges found and fixed (the Four Seasons had replaced "op. 8, nos. 5-12", and Prelude and Fugue No. 1 had replaced all of Book 1), and Verdi's Requiem and Monteverdi's Vespro are no longer listed twice. Opened C35 (historical composers credited as performers), C36 (arrangements listed as recordings of the original) and C37 (shared playback state between the two apps on one browser).
- **2026-12-08** — Library and saving pass (C38–C43). The listener could not save music from Now Playing or per recording on a work page, and library entries showed stale titles, raw dates and "Local Soundsible Library" as a label. Moved Soundsible's holding control and entity pin to `design/` (`HoldingButton`, `BookmarkButton`) and rebuilt Classic's saving on them (C38, C39); Now Playing's menu is now the recording menu. Library snapshot hydrated from the catalogue in the current language (C40). Tab labels fitted per bar (C41). Opened C42 with Q16 (Classic downloads) and C43 (raw key, instrumentation and uploader names).
- **2026-12-08** — Core review before the Classic listening experience (**Core review**). Closed C31; narrowed C30 (single-product engine modules moved into their product, the lyrics store's import of Soundsible removed, a test that keeps single-product modules out of the base on both engine and web); removed duplicated failure wells, a re-export shim and dead exports. Opened C44: Classic's web app downloads Soundsible's DJ, Autoplay, podcast and library stores because the player runtime composes them.
- **2026-12-08** — Classic icon. `scripts/generate_branding_assets.py` builds it from the Soundsible icon's shapes with `CLASSIC_PALETTE` (ivory field, five-line staff behind the disc, brass depth edges, cream front S) into `branding/logo-classic{,-rounded}.svg`, `public/icons/classic-icon.svg` and the `classic-icon-{192,512}.png` and `classic-apple-touch-icon.png` the web app's manifest and page head use; the disc-and-stylus placeholder is gone. Sidebar wordmarks name only the product: "soundsible", "classic", "TV".
- **2026-12-08** — Work identification (C45). Studied why a Shostakovich upload was imported as Guarnieri's Piano Concerto No. 2 with Rachmaninoff's movements, against copies of the maintainer's `library.db`, `classic_library.db` and `classic_catalogue.db` and the engine's resolution traces. Replaced `parser.score_track_for_work`, `parse_track_title` and the import's use of `search_catalogue` with `WorkIdentifier` on the shared decision; interpretations and movement inference keep only tracks identified as the work; imports, interpretation caches and inferred movements are versioned and decided again. On the maintainer's library (391 tracks) the import now names 34 tracks in 1.1 s, among them the Shostakovich upload as Op. 102 movement 2, and keeps movement numbers the catalogue has no list for (Tchaikovsky 5 II, BWV 1052 I–III); two single-file recordings of one quartet by different uploaders are no longer merged into one recording. A dry run of the reconcile on the same copies replaced all 24 imported recordings, saved Op. 102 next to the Guarnieri work (which the listener had saved on its own, a day after the import, so it stays) and did not bring back the 22 works the listener had removed after importing.
- **2026-12-08** — Audio state and shared matching (C46, C47). The maintainer reported recordings listed first as found that would not play. Traced one to an LPO Tchaikovsky 5 paired with a twelve-CD compilation by running time; replaced the weighted Hungarian pairing with `identification.assign` over work, movement, running time and title, and moved the audio state and the list order to the engine (`shared/classic/audio.py`). Then moved Soundsible's YouTube resolution, migration matching and artist/title orientation off weighted scores onto the same comparers. Re-decided the 2,271 cached resolutions of the maintainer's instance (copied from the container with `VACUUM INTO`) after each change and read every changed winner; the rules that came out of it (only stated names conflict on artist, a leading composer credit is not part of a title, extended mixes, radio edits and trailers are other versions) are in `resolution_confidence.py`.
- **2026-12-08** — One decision (C47). The maintainer pointed out that "decided the same way" was not "decided in one place": YouTube resolution, migration, orientation, reissues and catalog reconciliation each kept their own decision function, and lyrics and album lookup still used weights. Added `Level` and `Scale` to `shared/identification.py` and moved every one of them onto `decide`; unified the three version-marker lists and the title, artist and bracket readers into `music_identity` and `text_utils`; documented the layer in `ARCHITECTURE.md` (**Recognising music**). Re-decided the cached YouTube resolutions against the previous commit and read every changed winner.

## Sources

- [Open Opus](https://openopus.org/) · [openopus_api](https://github.com/openopus-org/openopus_api) · [concertmaster_api](https://github.com/openopus-org/concertmaster_api)
- [MusicBrainz API](https://musicbrainz.org/doc/MusicBrainz_API) · [Rate limiting](https://musicbrainz.org/doc/MusicBrainz_API/Rate_Limiting) · [Style / Classical / Works](https://musicbrainz.org/doc/Style/Classical/Works) · [Database download](https://musicbrainz.org/doc/MusicBrainz_Database/Download)
- [Wikidata data access](https://www.wikidata.org/wiki/Wikidata:Data_access) · [WDQS user manual](https://www.mediawiki.org/wiki/Wikidata_Query_Service/User_Manual) · [IMSLP API](https://imslp.org/wiki/IMSLP:API)
- [Apple Music Classical announcement](https://www.apple.com/newsroom/2023/03/apple-music-classical-is-here/) · [Apple Music style guide](https://help.apple.com/itc/musicstyleguide/en.lproj/itc57e6b1ce0.html)
