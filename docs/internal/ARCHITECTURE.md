## ARCHITECTURE – System overview

This document describes how the Soundsible repository is structured, which processes run where, and how data flows between components. For deployment and networking details see [INSTALL.md](../INSTALL.md); for knobs and env vars see [CONFIGURATION.md](../CONFIGURATION.md).

### 1. Mental model

Soundsible is a **self-hosted music environment**: a Python **Station Engine** exposes an HTTP API and real-time events, serves the **Station** web UI, and coordinates library management, playback state, and downloads. A separate optional **web launcher** helps start the server daemon from a browser. Optional **CLI** flows use the same engine entry points.

At runtime you typically have one of these engine modes:

- **Server daemon** (`run.py --daemon`) — one process listening on **port 5005** by default (`STATION_PORT` in `shared/constants.py`). It runs Flask, Socket.IO (async mode **gevent**), and background work (download queue, file watchers, optional library sync).
- **Desktop engine** — one process started with `run.py --desktop-engine` or `soundsible_engine.py`. It binds to **`127.0.0.1` on a random free port by default**, writes runtime state under the app config dir, and emits a single JSON readiness line on stdout before normal startup logs.
- **Web launcher** — optional Flask app on **port 5099** (`start_launcher.py` / `launcher_web/`). It does **not** serve the player; it only helps start or stop the engine and run first-time setup UI.

The **Station** UI is a responsive SolidJS application under `ui_web/`, served by the engine at **`/player/`** and **`/player/desktop/`**. Both routes use the same frontend; the desktop route additionally receives the owner-token bootstrap required by the desktop shell. The UI talks to the engine over REST and WebSocket (Socket.IO).

### 2. Repository layout (high level)

| Area | Role |
|------|------|
| `run.py` | Universal entry: venv bootstrap, then the **TUI** menu, the server **`--daemon`** (also what systemd runs), or desktop **`--desktop-engine`**. |
| `soundsible_engine.py` | Standalone desktop engine entrypoint that wraps `run.py --desktop-engine`. |
| `shared/` | Cross-cutting code: Flask API app (`shared/api/`), models, config paths, security helpers, SQLite access, job orchestration, audio files (`shared/media/audio_files.py`) and the download pipeline (`shared/downloader/`: yt-dlp, FFmpeg, the download pool and cloud sync). |
| `shared/identity/`, `shared/presence/`, `shared/media/`, `shared/acquisition/`, `shared/collection/` | Engine contexts for account access, device and playback state, audio and artwork, intake, and collection identity. HTTP and Socket.IO adapters call the context services. `tests/test_layering.py` checks the import boundaries. |
| `shared/main/` | **Soundsible** product package. `catalog`, `listening`, `podcasts`, `live` and `collection` hold its services. `pages` composes content and `commands.py` handles actions through those services. The product also owns Auto DJ (`dj`), lyrics, OpenSubsonic, migration and the relay. The base reaches the product through registration and the handlers it installs in `shared/product_hooks.py`. |
| `shared/classic/` | **Soundsible Classic** product package, registered the same way. `tests/test_package_boundaries.py` checks that the base imports neither product (two recorded exceptions) and that the products do not import each other. |
| `player/` | Library manager, queue, favourites, cache — **core playback and library** logic used by the API. |
| `ui_web/` | SolidJS + TypeScript Station frontend and Vite build. `ui_web/public/web-apps.json` lists the web apps (`/player/`, `/classic/`, `/tv/`). `src/main/` is Soundsible (including **Discover**), `src/classic/` Classic, `src/tv/` TV; `shell/`, `design/`, `stores/`, `lib/`, `types/`, `styles/` and `boot/` are shared, checked by `src/architecture.test.ts`. |
| `launcher_web/` | Small Flask app for the launcher pages and “launch/stop ecosystem” API. |
| `setup_tool/` | Storage providers (local folder, Cloudflare R2, Backblaze B2), scanning and uploads used by library and sync paths. |

See the [engine contract](platform/CONTRACT.md) for the routes, generated types
and the compatibility window shared by the clients.

### 3. Process and network view

```mermaid
flowchart LR
  subgraph clients [Clients]
    Browser[Browser / PWA]
    CLI[run.py TUI]
  end

  subgraph launcher [Optional launcher :5099]
    LW[launcher_web Flask]
  end

  subgraph engine [Station Engine :5005]
    API[Flask + Socket.IO]
    UI[Static UI /player/]
    BG[Background jobs and watchers]
  end

  Browser -->|HTTP + WebSocket| API
  Browser --> UI
  CLI -->|starts subprocess| engine
  LW -->|start/stop daemon| engine
  API --> BG
```

- **Starting the server daemon**: `shared/daemon_launcher.py` (terminal menu and web launcher) spawns `venv` Python with `run.py --daemon`, which calls `shared.api.start_api()` and binds **0.0.0.0:5005**.
- **Starting the desktop engine**: `soundsible_engine.py` or `run.py --desktop-engine` builds a `RuntimeConfig`, creates a short owner token file plus matching scoped auth token, writes `desktop-engine-state.json` under the config dir, and then starts `shared.api.start_api()` on loopback.
- **CORS**: `shared/api/origins.py` owns one list. REST CORS defaults allow localhost, private LAN, and Tailscale-style ranges (localhost only on a loopback bind) unless overridden by `SOUNDSIBLE_ALLOWED_ORIGINS`. The Socket.IO handshake accepts the engine's own origin (`Host`, or `X-Forwarded-Host` from a trusted peer) plus that list, or `SOUNDSIBLE_SOCKET_CORS_ORIGINS` when set; a handshake without `Origin` (native clients) is not checked.

### 4. Station Engine internals

**The contract.** Every route is declared in `shared/contracts/routes.json` with
its channel (session, sync, pages, commands, media), its audience (`public` for
what separately shipped apps reach, `web` for the engine's own web apps,
`interop` for `/rest` and agents) and the clients that call it; a test fails on
an undeclared route. The rules for changing public routes, the contract majors
and the generated types are in [the engine contract](platform/CONTRACT.md).


The Flask application lives in `shared/api/__init__.py`. It:

- Registers blueprints for **library**, **playback**, **downloader**, **config**, **discovery**, **podcasts**, and **agent** (`shared/api/routes/`).
- Serves the web player under `/player/`: prefers the `ui_web/dist` build when present, falling back to the `ui_web` source tree (override with `SOUNDSIBLE_WEB_UI_DIST=0/1`).
- Holds one **LibraryManager** and **FavouritesManager** per account, and the download subsystem. Playback runs on the devices; each player keeps its own up-next list and reports it through `PUT /api/playback/state`.
- Uses **Socket.IO** for live updates (e.g. library changes, downloader progress, playback coordination).

**Desktop sidecar contract**:

- The desktop engine emits one newline-delimited JSON readiness event on stdout with `base_url`, `host`, `port`, `pid`, `version`, `health`, and `owner_token_file`.
- Runtime state is mirrored to `desktop-engine-state.json` in the config dir so a future desktop shell can stop only the owned process by PID instead of killing by port.
- `GET /api/health` returns runtime directories, uptime, owner token file path, library stats, and active background-job state for shell diagnostics.
- `/player/desktop/` now receives the owner token through HTML bootstrap injection (`meta` + `window.__SOUNDSIBLE_OWNER_TOKEN__`) so the desktop player can call owner-protected routes without query-string hacks.

**Pairing primitives**:

- Owners create short-lived pairing sessions with **`POST /api/pairing/sessions`** and can inspect them with **`GET /api/pairing/sessions`**.
- Session payloads now include QR-ready connection metadata: candidate LAN base URLs, claim/player URLs, and a compact JSON `qr_text` payload suitable for encoding directly into a QR code.
- Clients claim a visible pairing code through **`POST /api/pairing/sessions/claim`**.
- Owners complete or cancel the flow through **`POST /api/pairing/sessions/<id>/confirm`** and **`POST /api/pairing/sessions/<id>/cancel`**.
- The shell can explicitly mark the QR sheet open or closed through **`POST /api/pairing/sessions/<id>/display-open`** and **`POST /api/pairing/sessions/<id>/display-close`**. If `auto_confirm` is enabled while display is open, a claim can complete immediately without a second owner round-trip.
- Successful confirmation creates a scoped `paired_device` bearer token in `auth_tokens`; owners can list and revoke those tokens with **`GET /api/paired-devices`** and **`POST /api/paired-devices/<token_id>/revoke`**.
- A claim may instead ask for `"credential": "session"` (the Android app does): only while the owner's sheet is open with auto-confirm, it signs the phone in as the account showing the code with an ordinary session cookie — full account scopes, not the reduced paired-device set. That session is linked to the pairing record, so it is listed and revocable under the same paired-devices routes. A hidden code is refused with `pairing_display_required` and stays unused.
- Settings → Devices draws the QR. The sheet points it at the address it is being viewed at (the Android app: its connected server), falling back to the engine's LAN suggestion only from loopback, since the engine cannot know an HTTPS or Tailscale address.

**Job orchestration** (`shared/api/orchestrator.py`): a small **JobOrchestrator** serializes metadata writes and runs bounded concurrent work (e.g. downloads) so heavy tasks do not stampede the library.

**Caching and single-flight** (`shared/api/memo.py`): every slow path in the API is a yt-dlp call measured in seconds — text search, stream-URL resolution, related mixes. `Memo` gives them a **bounded** TTL cache plus **single-flight**: concurrent callers for one key collapse onto whichever arrived first and share its result. This matters because a TTL cache alone only helps *after* the first call returns; while it is in flight the entry is absent, so N simultaneous requests for the same thing each pay full price. That is exactly the shape of a listener tapping a preview repeatedly, or a speculative prefetch racing the click it was meant to make instant. Used by:

| Path | TTL | Notes |
|------|-----|-------|
| `_get_preview_stream_url_cached` (playback) | 5 min, 20 s negative | An unresolvable video is remembered briefly so a retry storm is not a yt-dlp storm. |
| `_resolve_candidates` (catalog) | 30 s | In-flight window only; the durable cache is SQLite `get_cached_resolution`. |
| `youtube/search`, `youtube/peek`, `youtube/related` (downloader) | 5 min / 1 min / 5 min | `related` also re-checks the persistent SQLite cache inside the flight. |

Catalog resolve queues the winner's stream-URL resolution on the **preview prefetch worker** rather than blocking the response on it: the click that follows either finds the URL warm or joins the extraction already running.

**Resolving and playing a song nobody holds** (`shared/downloader/youtube/`, `shared/media/`): the measurements and reasons are in [fast resolution](performance/fast-resolution.md).

1. `streams.get_resolved_stream` asks YouTube's player endpoint directly (`innertube.py`) as a visitor the station has verified (`visitors.py`). With no usable answer it extracts with yt-dlp, which also reads the operator's cookies.
2. `preview_cache` runs one transfer per song, whoever asks. The bytes are held in memory; players that read fragmented MP4 are served from the first complete fragment, the rest from the finished file. When the CDN refuses the visitor, the transfer continues from the same byte as another one, then through yt-dlp.
3. The finished song is rewritten as a flat MP4 (`fragmented_mp4.py`, or ffmpeg for a layout it does not know) and published to `<cache>/previews/` with one atomic rename.

**Nothing on the loop waits for a disk** (`shared/cooperative.py`): the engine serves every request from one gevent loop, and file reads, SQLite commits and `fsync` never yield to it. A write that improves a later answer but decides nothing in this one goes through `write_behind`; work whose result the caller needs goes through `off_loop`. `shared/file_serving.py` does the same for every file sent.

**Download path**: queued items are processed in the background; completed tracks are merged into the main library metadata (`add_tracks_to_user_library`; `_sync_pool_to_main_core` for whole-pool admin operations). A catalog Recording MBID crosses the queue as acquisition evidence, is stored on the track and is embedded using MusicBrainz Picard's standard tag mapping (MP3, FLAC, MP4/M4A, Ogg Vorbis and Opus; WebM files are left untagged); folder scans recover the same identifier from supported tagged files. FFmpeg and yt-dlp are used via `shared/downloader/`.

**Library path**: `player/library.py` loads each account's canonical **`library.db`** and **`~/.config/soundsible/config.json`** for `PlayerConfig`; it can also use storage providers from `setup_tool/` for cloud-backed exports. One SQLite transaction stores the complete library snapshot: ordered tracks and playlists, settings, podcast state, normalized `artists`/`albums`/`track_artists`, and `track_user_state`. Entity IDs are deterministic and albums include their album artist, so unrelated records with the same title do not collapse. After that transaction commits, Soundsible atomically refreshes `library.json` as a portable export; an export failure does not roll back the library.

Each track carries **`added_at`**, the moment *this account* first took hold of the song. One rule, owned by `shared/collection/library_dates.py`, decides it: the date is written once, when a song enters the library, and every other form the same song later takes adopts it. A download of a song you had saved keeps the day you saved it; hearting a downloaded song dates its entry from the file; a folder scan that finds the file of a saved song keeps the save. `Holdings.claim` is the single decision point — an identity the account already holds (as a file or as a saved entry, matched on the same identity keys the player uses) answers with the date it has been held since, and only an identity held nowhere gets a new one. The shared pool's own date is never an account's: it says when *the pool* got the file. Once stored, a track's date is carried across a re-keyed id and never rewritten. Nothing retro-dates a library whose dates were written before this rule; that would be a guess. It is what "recently added" means in the player, in `getAlbumList2`'s `newest`, and in a Subsonic album's `created`. A library from before the column existed is dated once, on open, from each file's own mtime, falling back to its position in the manifest for a file that cannot be reached; `last_updated` is deliberately not used, because every row carries the instant of the last rewrite. The player merges files with saved-but-not-downloaded songs on this one field, and because both forms of one song carry the same date, a download or a heart never moves a song in that order.

`POST /api/library/scan` queues an account-scoped scan on the orchestrator's
disk-limited background lane. It reads the configured music roots in place and
merges its delta against the newest SQLite revision under the serialized
metadata lock, so a scan cannot overwrite a concurrent download. Absolute
paths and file mtimes remain machine-local SQLite fields and are excluded from
`library.json`. Playback accepts them only while their resolved targets remain
inside a currently configured root. Rescans add or re-key files but never purge
missing ones; removal remains an explicit maintenance action.

**Catalog browsing**: `shared/main/routes/library_catalog.py` serves
`/api/library/albums`, `/api/library/artists`, `/api/library/genres` and
`/api/library/years` from that same normalized projection, so the player browses
the records and credits `/rest` browses rather than regrouping the flat manifest
in the browser — which made a display string into a performer and merged two
records that share a title. Album orderings are validated against
`DatabaseManager.ALBUM_ORDERINGS`, the table `getAlbumList2` orders by, so the
two surfaces cannot disagree about what "by year" means. Entities answer with
track ids: the player already holds every track it can play, keyed by id, with
its favourite mark and loudness reading attached.

An account without a canonical marker is migrated once using the previous manifest precedence. Its config-dir manifest is preserved as `library.json.pre-sqlite.bak`; fresh accounts receive an empty canonical database. After migration, JSON edits and mtimes are ignored: other writers are observed through the SQLite revision, and `/api/library/sync` reloads SQLite and regenerates the exports.

**OpenSubsonic path**: `shared/main/routes/subsonic.py` serves `/rest`, reading that same catalog and serving bytes through the path `/api/static/stream` uses. `shared/main/subsonic/` holds what the views decide with: the XML/JSON/JSONP envelope, the per-account credential (encrypted, because the protocol's `md5(password + salt)` handshake cannot be checked against a hash), the `Child`/`AlbumID3`/`ArtistID3` serializers, and the ffmpeg transcode. This surface is **outside `/api`**, so the `before_request` hook leaves it anonymous and it authenticates itself — with no trusted-network shortcut, since it can be reached through a funnel. See [OpenSubsonic](../OPENSUBSONIC.md).

**Scrobbling path**: `shared/scrobble/` reports plays to ListenBrainz, Last.fm and Maloja for the accounts that connected one ([guide](../SCROBBLING.md)). No client implements it. `PUT /api/playback/state` hands each device's own publication to `ListeningObserver` (`observer.py`), which counts wall-clock listening between publications and decides once, for every client, when a song has become a play (`listen.py`: half its length or four minutes). State written on a device's behalf by a handoff or an agent is not read: it is an instruction, not something heard. The OpenSubsonic `scrobble` method enters at the same point with the app's own decision. A play is written to the account's `scrobble.sqlite3` before anything is sent and removed when the service answers; one `scrobble-delivery` thread sends in order, backs off per connection, and stops for a connection whose token was revoked until the account connects again. Service tokens are encrypted with `scrobble.key` (`shared/keyfile.py`, which the Subsonic credential also uses). `shared/api/routes/scrobble.py` only connects, pauses and disconnects services; a server chosen by address is admin-only because the engine sends requests to it from inside its own network.

**Device registry and handoff**:

- Clients register with **`POST /api/devices/register`** using `device_id`, `device_name`, and `device_type` (`mobile`, `desktop`, or `agent`). The registry is process-local and scoped through the same playback scope resolver as playback state.
- Socket.IO clients still join **`playback:{scope}:{device_id}`** rooms through `playback_register`; that event also refreshes the registry for existing web clients.
- Playback state remains isolated by `scope` and `device_id`. Clients publish state with **`PUT /api/playback/state`** and stop requests use **`POST /api/playback/notify-stop`**.
- **`POST /api/playback/handoff`** reads the source device state, emits `playback_stop_requested` to `playback:{scope}:{from_device_id}`, writes the target device state with the existing playback-state helper, and emits `playback_start_requested` to `playback:{scope}:{to_device_id}`. It does not broadcast across scopes or unscoped rooms.

**Agent API**:

- Agent tokens are created with **`POST /api/agent/token`**. This route is admin-protected using the same policy as other admin routes (`SOUNDSIBLE_ADMIN_TOKEN` when configured, otherwise trusted LAN/Tailscale compatibility).
- Scoped auth tokens are stored in SQLite `auth_tokens` as hashes only. The desktop engine uses an `owner` token, and agents use scoped `agent` tokens. Legacy agent routes still preserve compatibility with the older `agent_tokens` table.
- Agents authenticate with `Authorization: Bearer <token>` or `X-Soundsible-Agent-Token`.
- **`GET /api/agent/verify`**, **`POST /api/agent/play`**, and **`POST /api/agent/command`** require `@require_agent_token`.
- Agent control targets a supplied `device_id` or the most recently registered non-agent device in the current scope. Commands emit to `playback:{scope}:{device_id}` rooms and reuse playback state for `play`/handoff-style starts.

**Search discovery feed and providers** (`shared/main/routes/discovery.py`,
`shared/main/listening/discovery_intelligence.py`):

- The browser cannot call `api.deezer.com` (CORS). The Station exposes **`GET /api/discovery/deezer/<path>`**, which forwards **allowlisted** Deezer paths only (e.g. `chart`, `search`, `playlist/<id>`, `track/<id>`, `artist/<id>/top`) and returns Deezer’s JSON unchanged.
- Requests are **rate-limited** per IP (`discovery_deezer`). The engine needs **outbound HTTPS** to Deezer.
- **`GET /api/discovery/music/feed`** is an internal ranked discovery contract. It
  assembles local-library,
  favourite, playlist, listening-history, Deezer, and cached YouTube-related
  candidates; the server then ranks sections, diversifies artists, and removes
  cross-section duplicates. A local result is returned without waiting for
  provider extraction, while the fuller response is refreshed in the
  background and served stale-while-revalidate.
- Playback discovery pools can consume that contract without changing the
  existing **Search** presentation. **Library** remains the root route.
- **`POST /api/discovery/music/plan`** is the generated-listening contract for
  Autoplay, Radio, and DJ. The Station assembles playable local,
  seed-related, cached graph, and artist candidates, applies the account
  profile, diversity, exclusions, and intent/profile policy, then returns the
  final ordered segment. A single browser coordinator owns cancellation,
  retries, and refill; it never re-ranks the server response.
- Normal playback has one session continuation: Autoplay off, Autoplay on
  (`follow`) or Radio (`fixed`), mutually exclusive by type, with no value
  meaning the account default. Every upcoming entry belongs to one queue
  collective (`collectiveOf`: requests, collection, radio, autoplay); the
  queue view (`projectNormalQueue`) and the store's removals read membership
  from that one function. The web runway owns continuation changes and
  releases only unplayed generated entries; Android applies the same commands
  against its native program identity. Both clients project legacy Radio
  through their session codecs. See the
  [playback queue contract](PLAYBACK_QUEUE_CONTRACT.md#normal-presentation).
  DJ uses the v6 compositional contract: route occurrences determine
  what will sound, while visible ephemeral sources independently steer the
  generated runway. Sources accumulate, and the most recent one opens a
  session; heard tracks provide rolling one-hop context only after they
  actually sound. Exact placement and exclusions remain session-local, with no
  waypoint state or hard musical boundary. The route comes from stochastic
  graph walks over the sources. A deterministic sample is chosen before reading
  analysis; measured songs are then ordered by transition quality and continuity
  in notes/s, LUFS, spectral flatness and tempo, scaled by the sample's own
  dispersion. Unmeasured songs retain their sampled slots. Signal analysis
  also shapes each transition: measured outros/breakdowns place the exit, and
  an incoming drop can land on an outgoing phrase at the executed playback
  rate. Tempo reliability gates beatmatch independently of tonal confidence.
  Section interpretation stays in the server; web and Android execute the
  same bounded cues. It does not use an LLM or silently apply the account's
  global taste profile.
  The map of DJ responsibilities, their contracts and the differences between
  route policies are in [DJ architecture](dj/ARCHITECTURE.md). The facade
  `shared/main/listening/dj_engine.py` keeps the public imports; `shared/main/dj/store.py`
  owns the only cache and the jobs, and the musical modules are pure.
  Search does not use the queue planner and its UI is unchanged.
- **Playback and downloads** resolve a catalog recording through the shared
  YouTube candidate service, then stream or acquire the selected upload. The
  provider layer shares evidence across requests. Search, Discover, Radio, DJ
  and download confirmation keep their own rules for selecting from it.
  See [music provider pipelines](discovery/PROVIDER_PIPELINES.md).

**Universal search** (`shared/main/routes/catalog.py`):

- `GET /api/catalog/search` runs library, Deezer, MusicBrainz, and plain
  YouTube providers concurrently and returns one deterministically ranked mixed
  list. Provider failures are reported as partial failures; surviving results
  remain usable. MusicBrainz only corroborates, so an answer never waits for it
  beyond a 0.25 s grace.
- `stage=quick`, here and on `GET /api/v1/pages/search`, answers without waiting
  for the network: the library and the provider rows already kept, ranked and
  sectioned by the same code, with every missing provider in `partial_failures`
  (`partial` on the page). It asks no provider for anything, because clients send
  it while somebody types. The complete search they send once the typing pauses
  does. Any other `stage` is the complete answer.
- Ranking is query-only. It never reads recommendation signals, favourites, or
  account preferences, including for tie-breaking. Ownership is an action-state
  badge, not a rank boost.
- The library provider takes its candidates from a folded on-disk index in
  `library.db` (`shared/collection/library_search.py`) only when a fingerprint proves the
  index describes the in-memory library; otherwise (unsaved edits, an outdated
  index) it scans every track. Either way the same ranker orders the same rows —
  see [local search index](performance/local-search-index.md).
- **The server owns the layout.** The response carries `top_result` (an item id
  or `null`) and an ordered `sections` list of
  `{id, layout, item_ids, total}` — `layout` is one of
  `hero | rows | grid | grid_round`, and `total` is the pre-cap count so a client
  can offer "see all N" without asking again. Section order is part of the
  answer: an artist-name query leads with artists, an album name with albums.
  Every search surface renders that one order (`ui_web/src/lib/searchSections.ts`);
  the Search route and the NORMAL panel used to hardcode two different ones.
  Clients send `type=all` and filter tabs locally — a `type=artist` request costs
  a full provider fan-out for a strictly smaller answer.
- **`top_result` is gated, not just "the first row".** It is emitted only above a
  score floor, and an artist or album additionally has to beat the best row of a
  different type by a margin — otherwise the type boost alone decided it, which
  is not evidence. No card is better than a wrong one: it is the largest target
  on the page and, for an entity, it navigates away.
- **Ranking signals**, all derived from the query plus the rows the providers
  just returned: tiered title/artist matching over accent-folded text
  (`shared/text_utils.fold_text`) with order-free token matching; a coverage
  factor so a title the query nearly fills outranks a long one it merely prefixes
  (release boilerplate is stripped first, so `(Official Video) [HD]` costs
  nothing); popularity ranked *within* each `(source, type)` cohort and bounded
  below the smallest text tier, since raw popularity is incomparable across
  providers and a source that publishes none scores the neutral midpoint; a
  corroboration bonus when several providers name the same entity; and an
  artist/album intent bonus when a quorum of the top songs share one name that
  also matches the query.
- Rows from different providers that resolve to the same recording collapse into
  one. The surviving row and its position are chosen by query-only score;
  ownership only merges into the survivor's action state, so an owned copy makes
  the row instantly playable without moving it up the page. Rows whose durations
  disagree by more than a few seconds are treated as different cuts and stay
  separate. YouTube rows are excluded from title-based collapsing, because their
  titles embed the artist and the parse that would match them is the change most
  likely to hide the exact row somebody was looking for.
- Repeated public creator results may supply a one-edit intent correction
  (`fari` → `El Fary`). Literal matches remain in the response.
- Search keeps each provider's public rows, not its answers
  (`shared/main/catalog/provider_rows.py`): they are shared by every account,
  survive a restart, and are served stale while one request refreshes them. The
  library rows and the ranking are computed for each request, so a song just
  saved shows as owned. Lifetimes, bounds and budgets are in
  [music provider pipelines](discovery/PROVIDER_PIPELINES.md#provider-rows-of-universal-search).
- Artist and album bodies are cached in `Memo` (`shared/api/memo.py`), which is
  bounded *and* single-flight: concurrent callers collapse onto one fan-out
  instead of each running their own. Keys are account-scoped because the bodies
  carry `in_library` state.

**Local recommendation profile** (`shared/main/listening/discovery_intelligence.py`,
`shared/database.py`):

- Each account has transactional `discovery_events` and
  `discovery_signals` tables in its own `library.db`, plus an inspectable local
  `listening-events.jsonl`.
- Discovery, Radio, DJ, Autoplay, and podcast recommendations use the same exact
  identity multiplier. `not_interested` is soft, monotonic, undoable, and
  bounded above zero; it never becomes a blacklist. Search and manual queues do
  not call this ranker.

**Recognising music** (`shared/identification.py`, `shared/music_identity.py`):

Every question of the form "is this the same recording, work or release as
that?" is answered by one decision, in both products. Search ranking (which
rows best answer a query) and recommendation ranking are different questions
and do not use it.

- **Reading text.** `music_identity` reads what titles and credits say:
  `song_title_words`, `plain_words`, `artist_name_words` and `version_markers`
  (one list of version markers: live, remix, extended, radio edit…).
  `text_utils` holds the text primitives under them (`match_tokens`,
  `strip_featuring`, `strip_brackets`).
- **Comparing.** Each comparer answers one dimension with an `Agreement`:
  agree, conflict or cannot tell (`compare_words`, `compare_credits`,
  `compare_ids`, `compare_sets`, `compare_duration` with a named
  `DurationTolerance`, and `compare_all` for several of one kind).
- **Deciding.** A caller builds one `Comparison` per candidate (a dict of
  dimension → agreement) and declares a `Scale`: the `Level`s an answer can
  have, surest first, each with the agreements that earn it and the conflicts
  it tolerates. `decide()` takes the surest level any candidate earns, rules
  out every candidate with a conflict that level does not tolerate, and names
  the one candidate whose agreements no other's contain; `same_entity` and
  `representative` say which candidates are one entity for the question and
  which of them to answer with. `assign()` pairs two lists with it, and
  `Scale.grade()` asks whether one candidate is enough on its own.

| Question | Scale |
| --- | --- |
| Which YouTube upload is this recording | `resolution_confidence.UPLOAD_SCALE` |
| Which library track is this export row | `migration.match.LIBRARY_SCALE` |
| Which owned file is this catalog recording | `catalog_reconciliation.OWNED` |
| Which lyrics are this song's / this cut's | `lyrics.LYRICS`, `lyrics.TIMED_LYRICS` |
| Which Deezer album is this release | `routes.catalog.RELEASE` |
| Does a catalog row confirm this artist/title reading | `artist_title_orientation.READING` |
| Which classical work is this track | `classic.identification.WORK` |
| Which upload is this release track / this movement | `classic.resolver.TRACK`, `classic.resolver.MOVEMENT` |
| Are two releases one performance | `classic.interpretations.SAME_PERFORMANCE` |

A wrong answer is fixed where it comes from: in what a comparer reads, or in
what a level needs or tolerates. No caller keeps a decision of its own.

### 4A. Playback loading contract (client)

The engine cannot make a cold preview instant — there is a request to YouTube behind it, and sometimes a yt-dlp extraction — so the UI is built to make the wait *legible and idempotent* rather than pretend it is not there. Three rules, all in `ui_web/src/stores/index.ts` and `ui_web/src/lib/audio.ts`:

- **Idempotent.** `loadIndex` treats a request for the entry that is already active as a no-op (or a resume, if paused). Repeated taps on a row cost nothing; only `{ restart: true }` replays from 0:00. `playCatalogItem` (`lib/catalogItem.ts`) does the same for rows that still need resolving.
- **Last click wins.** Assigning `src` aborts the previous fetch, and `audio.ts` tags each attempt with a sequence number so the superseded `play()` rejection — an `AbortError` — is swallowed instead of being reported as the new track failing. `audioService.stop()` (teardown, not pause) clears `src` so the engine stops streaming bytes nobody is listening to.
- **Visible.** `playback.isLoading` / `playback.loadError` drive a spinner and an indeterminate progress sweep in the OmniBar and the NORMAL transport, a retry affordance on failure, and a spinner on the specific row that was tapped. A failed track auto-advances, bounded to 3 consecutive skips.

A failed load surfaces on two channels (`play()` rejects **and** the element fires `error`), so failure reporting is keyed by a load generation — the first report retires the attempt and the duplicate is ignored.

### 4B. Playback queue contract (client)

The Solid player uses occurrence-based manual, context, and generated lanes.
Its single generated-session coordinator and the ordering, replacement,
shuffle, Radio, DJ, and Autoplay semantics are normative in
[`PLAYBACK_QUEUE_CONTRACT.md`](PLAYBACK_QUEUE_CONTRACT.md).

### 5. Data and configuration (conceptual)

One engine serves **several accounts**. State splits in two: what belongs to the
machine, and what belongs to a person.

**Instance-level** (one copy, admin-managed):

| Location | Purpose |
|----------|---------|
| `<config>/instance.db` | Accounts, credentials (`auth_tokens`, `agent_tokens`), pairing sessions, and the content-addressed caches everyone shares (YouTube resolution, related mixes, lyrics). |
| `<config>/config.json` | Storage backend and credentials (`PlayerConfig`). |
| `<config>/output_dir`, `<config>/music_dir.json` | Where the shared music pool lives. |
| `<config>/cookies.txt` | yt-dlp cookies. |
| `download_jobs` in `<config>/instance.db` | One download queue; each row carries `user_id`. A legacy `download_queue.json` is imported once and kept as `download_queue.json.sqlite.bak`. |
| `<music>/tracks/<hash>.<ext>` | **Shared audio pool.** The track id *is* the content hash, so two people who own the same song point at the same file — nothing is downloaded or stored twice. A file leaves only through `shared/collection/library_lifecycle.py`: deleting a track, clearing a library or deleting an account records an intent in `audio_cleanup`, and the download pump deletes the file once no account uses it — a `tracks` row or a `collection_files` binding, never a saved song's `lib:` key. A library without the collection model still holds the files its `favourites.json` and playlists name; one that has not run `described-saved-songs` holds the files its `lib:` keys name, which that migration reads as evidence. Files left by deletions from before those intents existed are recorded once per music folder by `reconcile()`. |
| `<music>/library.json` | Instance catalog of what is physically on disk (written by the download pool, `shared/downloader/`). |
| `<cache>/previews/`, `<cache>/covers/` | Shared, content-addressed. |
| `<cache>/catalog-search.sqlite3` | What public providers answered to past searches, under hashed queries. Disposable. |
| `<data>/telemetry/` | `setup-events`, `migration-events`. |

**Per account**, under `<config>/users/<user_id>/` and `<data>/users/<user_id>/`:

| File | Purpose |
|------|---------|
| `library.db` | Canonical library: ordered tracks and playlists, settings, podcast state, normalized artist/album catalog, per-track state, and machine-local scan paths/fingerprints. Also a derived local search index, rebuilt from those rows when needed. |
| `library.json` | Portable export of your canonical library for recovery and cloud interoperability. The first migration also keeps `library.json.pre-sqlite.bak`. |
| `favourites.json` | Legacy saved-song import, retained once for restoration; SQLite is authoritative. |
| `playback_state.json`, `discovery_settings.json` | Cross-device resume and discovery opt-in. |
| `telemetry/listening-events.jsonl`, `telemetry/play-timing.jsonl` *(data dir)* | Listening history — the input to *your* recommendations. |

Editing a song's title, artist, album or cover never touches its audio file
(`/api/library/track-labels/<id>/…`, used by the web player and the Android
app). The labels are written to your `library.db` and the cover to the
account's artwork sidecar, so the id, its playlist slots, play counts and
offline copies stay as they are, and nobody else sees the edit. The download
pool's own catalog only mirrors those labels while a single account owns the
music folder.

**Collection identity is independent of audio.** An account's `library.db`
stores stable `collection_items`, provider evidence in `collection_keys`,
explicit online/file bindings in `collection_sources`/`collection_files`, and
personal play counts/ratings in `collection_user_state`. Playlist references,
saved status and favourites point to the same item. A file's content hash, a
provider video ID and a queue occurrence remain separate identities.

`GET /api/library/collection` reads items, files, saved properties, playlists
and settings in one transaction. Web and Android browse that resource instead
of reconstructing songs from file and saved snapshots. Car/iOS browse exposes
the same stable item alongside a separate audio source. Playback and offline
copies retain their selected bytes when another source arrives.

Legacy JSON saved songs and provider/file playlist IDs migrate once. Exact,
unambiguous evidence associates an incoming source; shared video/ISRC evidence
does not merge separate editions. Unresolved references remain visible and
unavailable. Compatibility endpoints write the same SQLite entities. See
[the collection contract](audits/COLLECTION_IDENTITY.md) for migration and API
negotiation. Collection dates survive source changes; favourite dates track the
mark, not acquisition.

Exact filenames and fields may evolve; treat the code under `shared/` and `player/` as the source of truth.

### 5A. Accounts, sessions, and the identity gate

- **Accounts** live in `shared/identity/users.py` (policy) over the `users` table. Roles are
  `admin` and `member`. Passwords are scrypt hashes (`werkzeug.security`).
- **Sessions** are opaque 32-byte tokens stored *only as SHA-256 hashes* in
  `auth_tokens` with `kind='session'` and a `user_id`, delivered as an HttpOnly
  `sb_session` cookie. The cookie rides along with the Socket.IO handshake, so
  real-time auth is free.
- **`instance_requires_login()`** is the switch. It is `False` in exactly one
  case — a single account with no password, which is what a migrated single-user
  install looks like — and `True` from the moment a second account exists or the
  only account gets a password.
- **One gate, not 126 decorators.** `before_request` in `shared/api/__init__.py`
  resolves the caller, returns **401** for any `/api/*` outside a small public
  allowlist (`/api/auth/state`, `/api/auth/login`, `/api/auth/logout`,
  `/api/health`, `/api/pairing/sessions/claim`), and binds the user for the rest
  of the request. Managers underneath resolve their paths through that binding
  (`shared/identity/user_context.py`), and asking for a user directory with nobody bound
  raises rather than silently falling back.
- **Scopes**: members hold `library:read`, `library:write`, `playback:control`,
  `download:add`, `admin:config` (their own preferences). Admins additionally hold
  **`admin:instance`** — music folder, storage backend, downloader tuning,
  cloud sync, and account management — plus `admin:dangerous`.
- **Real-time isolation**: each socket joins a `user:{user_id}` room;
  `library_updated` and `downloader_*` are emitted there, never broadcast.
  Playback rooms stay `playback:{scope}:{device_id}` where the scope is the user id.
- **Migration** (`shared/identity/multiuser_migration.py`) runs on every boot and is
  idempotent. On a pre-multiuser install it creates the admin account, moves the
  flat state under `users/<id>/`, copies the instance tables out of the old
  `library.db` (so paired devices and warm caches survive), and leaves the
  originals renamed `*.singleuser.bak`.

### 6. Security notes (brief)

- **Path and network hardening** live in `shared/identity/security.py` and `shared/identity/hardening.py` (e.g. admin actions on the launcher, rate limits, response headers).
- Playback registration uses scoped Socket.IO rooms so stop/resume semantics stay consistent across tabs/devices where implemented.
- REST CORS is controlled by `SOUNDSIBLE_ALLOWED_ORIGINS`; include mobile app origins there when they are not covered by the default localhost/LAN/Tailscale patterns. Agent requests may use `Authorization` or `X-Soundsible-Agent-Token`, both allowed by API CORS.

### 7. Related documentation

- [INSTALL.md](../INSTALL.md) — headless operation, reverse proxy, Tailscale.
- [VPS_RELAY.md](../VPS_RELAY.md) — verified private residential egress for bot-blocked VPS hosts.
- [AGENT_INTEGRATION.md](../AGENT_INTEGRATION.md) — API guide for OpenClaw, Hermes agents, and local assistants.
- [CAR_INTEGRATION.md](../CAR_INTEGRATION.md) — car media surfaces, `/api/car/*`, and native companion contract.
- [CONFIGURATION.md](../CONFIGURATION.md) — configuration surfaces and environment variables.
- [troubleshooting-yt-dlp-formats.md](../troubleshooting-yt-dlp-formats.md) — yt-dlp format issues when using cookies.
- [LEGAL.md](../LEGAL.md) — acceptable use.
