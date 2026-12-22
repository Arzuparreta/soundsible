# The engine contract

What every Soundsible client may rely on from the engine, and the machinery that
keeps the engine and its clients in step. The reasons behind each rule are in
the [platform handoff](HANDOFF.md); this page is the reference.

## Channels

Every route belongs to one channel. The channel says what kind of exchange it
is, not which feature it serves.

| Channel | Carries | Transport |
| --- | --- | --- |
| `session` | sign-in, pairing, tokens, the handshake | REST |
| `sync` | the account's own collection and state | REST, cursor |
| `pages` | content the engine composes: search, catalog artist and album, podcast directory and show, Home | REST |
| `commands` | mutations and plan requests | REST `POST`/`PUT`/`PATCH`/`DELETE` |
| `media` | audio bytes and artwork | HTTP with `Range` |
| events | changes and live state | Socket.IO (not routes; see [events](#events)) |

Two more values describe routes that are not API channels: `app` (a web app's
documents and assets) and `subsonic` (the OpenSubsonic protocol under `/rest`).

## Audiences

| Audience | Who calls it | How it may change |
| --- | --- | --- |
| `public` | a client that ships apart from the engine: the Android APK (its native code *and* its packaged web bundle) and the iOS app | only additively while its contract major is served |
| `web` | only the web apps this engine serves itself (`/player/`, `/classic/`, `/tv/`, the desktop shell's player) | freely |
| `interop` | third-party protocols and agents (`/rest`, `/api/agent`) | by that protocol's own rules |

## Contract majors

- **v0** is every `public` route outside a versioned prefix: the routes the
  APKs released before the handshake reach. An unversioned path without a
  contract header uses major 0.
- **v1** and later live under `/api/v<major>/`.
- Within a major only additive changes are allowed: new optional fields, page
  kinds, section layouts, commands, capabilities. Clients ignore what they do
  not know.
- The engine serves the current and the previous major. A new major is cut only
  when the owner decides; it groups every incompatible change pending at that
  moment. The release that stops serving a major carries `impact:major`.
- The engine adapts previous-major routes to its services. During the v0
  transition, the packaged Android bundle and Auto keep their existing v0
  transport for stations that predate the v1 channels.
- Agents never start a new major on their own: they make the change additive or
  propose the major to the owner.

`shared/contract_versions.py` holds `CURRENT_MAJOR` and derives
`SERVED_MAJORS` from it.

## The session handshake

`GET /api/session` (`session.SessionResponse`) is outside every major, so an
app of any age reaches it, and it only ever grows. It needs no sign-in. Every
client reads it when it connects.

- The client sends the major it was built for in `X-Soundsible-Contract`; no
  header means 0. The answer's `contract` gives the engine's current major, the
  majors it serves and a verdict: `ok`, `update_app` (the app's major is older
  than every major served) or `update_engine` (newer than the engine's current
  one). Outside the window the app says which side to update instead of
  failing screen by screen.
- Any other route that receives a major the engine does not serve answers
  `400 {code: "contract_unsupported", verdict, served}`; an unreadable header
  answers `400 {code: "contract_invalid"}`. Without a header, a versioned
  path supplies its own major, including Media URLs opened by native players.
  When both are present and disagree, the route answers `400 contract_mismatch`.
- `account` (with its `scopes`), `products` and `capabilities` describe the
  caller. Before sign-in on an engine that requires it they are `null`, `[]`
  and `[]`.

An iOS claim with `app_access: true` adds `library:write` when it claims an
account's visible, auto-confirming code. For administrators it also adds
`download:configure`, which authorizes the station's downloader preferences.
The paired credential stays account-bound and revocable. Demotion removes its
effective downloader permission. iOS paired credentials minted before app
access, of accounts that are not disabled, get the same scopes once at schema
setup (`_grant_ios_pairing_app_access` in `shared/db/schema.py`).

## Capabilities

A capability is a named feature; the vocabulary is the enum
`session.Capability`. Each component declares what it offers in its
`ComponentSpec.capabilities`: the base `remote`, `downloads`, `offline`;
Soundsible `search`, `discover`, `discovery_pages`, `radio`, `autoplay`, `dj`, `podcasts`, `podcast_directory`, `live`,
`lyrics`, `playlist_editing`; Classic `classic`. The handshake lists those of the enabled
components that the caller's scopes allow (`shared/capabilities.py`: `remote`
needs `playback:control`, `downloads` needs `download:add`, `playlist_editing`
needs `library:write`, and the other capabilities need `library:read`). A client shows a control only for a listed capability it
implements, and ignores names it does not know. A test fails when a declared
capability is missing from the schema or a word in the schema is declared by
nobody; adding one is an additive change.

`discovery_pages` advertises the versioned Discover and New Releases Pages.
`discover` also appears on stations that serve Discover through the v0 feed.
`discovery_settings` advertises `GET /api/v1/session/discovery-settings` and
the learning Commands. The read returns the account's `learning_enabled`
setting and requires `library:read`.
`listening_events` advertises `POST /api/v1/session/listening-events` to
authenticated accounts with `library:read`. Older stations omit it.
`playlist_reordering` advertises the collection-wide ordering command to
callers with `library:write`.
`playlist_artwork` advertises the artwork argument on `update_playlist` to
callers with `library:write`. Sync carries custom choices in
`settings.playlist_covers` and provides station Media paths for preview art.
`podcast_country_settings` advertises `GET /api/v1/session/podcast-country`
to callers with `library:read`. It returns the account's current storefront
and the supported storefront codes independently of directory-provider calls.
`autoplay_settings` advertises the command for saving the caller's personal
Autoplay default and requires `library:read`.
`track_metadata_editing` advertises the metadata and cover writes for exact
file Refs and requires `library:write`.
`downloader_preferences` advertises `GET` and `POST` on
`/api/v1/downloads/preferences`. These exchange download quality and automatic
update settings through `admin:instance` or `download:configure`.
`playback_settings` advertises `GET /api/v1/session/playback-settings` and the
`set_volume_leveling` / `set_dj_mixing` Commands (`station:playback`) for
account-synchronized audio preferences.
`scrobbling`, `account_admin`, `library_maintenance`, `subsonic_access`, and
`library_migration` advertise station settings and administration surfaces
gated by the account's scopes and station configuration.

## Versioned Session Auth & Preferences

`POST /api/v1/session/login`, `POST /api/v1/session/invite-accept`,
`POST /api/v1/session/password`, and `POST /api/v1/session/logout` provide
token-backed authentication and password rotation for native clients without
cookie dependencies. `GET /api/v1/session/playback-settings` returns
`autoplay_enabled`, `volume_leveling`, and `dj_mixing`.

## The route catalog

[`shared/contracts/routes.json`](../../../shared/contracts/routes.json) declares
every route the engine serves, one line each: channel, audience, fate and the
clients whose shipped code names it. `scripts/route_catalog.py` derives the
consumers by scanning the clients (the web entries by import reachability, the
Android Kotlin, the iOS Swift, the desktop shell's Rust) and checks the
catalog. `tests/test_route_catalog.py` fails when:

- the engine serves a route the catalog does not declare, or the catalog
  declares one nobody serves;
- a route a separately shipped client names (`android`, `android-native`,
  `auto`, `ios`) is not `public`;
- a route under `/api/v<major>/` is not `public`, or names a provider
  (`youtube`, `deezer`, `musicbrainz`, …);
- the recorded consumers differ from the scan
  (`python scripts/route_catalog.py --write` refreshes them).

Adding a route therefore means declaring it. Channel, audience and fate are
decisions; consumers are measured.

A route's `fate` is `keep`, or `replaced` with `replaced_by` naming the route
that supersedes it. A replaced `public` route stays served while its major is
in the window.

## Schemas and generated types

Each `shared/contracts/api/<namespace>.schema.json` (and, for events,
`shared/contracts/events/`) is one namespace. A definition is named
`<namespace>.<Definition>`; names are unique across files, because Swift and
Kotlin keep every definition in one module. A file references another file's
definition with `{"$ref": "<namespace>.schema.json#/$defs/<Definition>"}`.

`scripts/api_contract.py` is the only generator ([Q4](HANDOFF.md#decisions)):

| Piece | Where |
| --- | --- |
| Loading, cross-file references, the validator | `scripts/contract/schema.py` |
| TypeScript emitter (`ui_web/src/lib/generated/<namespace>Contract.ts`) | `scripts/contract/typescript.py` |
| Swift emitter (`ios/SoundsibleKit/Sources/SoundsibleContract/<Namespace>Contract.swift`) | `scripts/contract/swift.py` |
| Kotlin readers (`android/app/src/main/java/com/soundsible/android/contract/<Namespace>Contract.kt`) | `scripts/contract/kotlin.py` |
| Which namespaces reach which language | `TARGETS` in `scripts/api_contract.py` |

`python scripts/api_contract.py --write` regenerates everything; `--check`
fails when a generated file is stale (`tests/test_api_contract.py`). A schema
with no declared target fails the check too.

What the Swift emitter guarantees, so that additive changes stay additive:

- An enum value the build does not know decodes as `.unknown(String)`.
- Unknown object keys are ignored.
- A required property is decoded strictly; an optional or nullable one is `T?`.

**Responses are validated in every test.** A route's catalog entry may name a
`response` definition (or a list, any of which may match).
`tests/conftest.py` validates every successful JSON answer of such a route, in
every test that calls it. Declaring the response is therefore the whole of
wiring a new schema into the engine's tests.

## References

Every channel names a thing by its Ref, `"<kind>:<id>"` (`shared/refs.py`).
Clients store, compare and send Refs back; they never take one apart.

- **Kinds.** The base declares `item`, `file`, `album`, `artist`, `playlist`, `show`,
  `episode`, `catalog_track`, `catalog_album`, `catalog_artist`, `station`
  (`catalog_track` is a recording outside the collection, such as a Radio
  preview). A product adds its
  own with `refs.register_kinds` when its component registers (Classic:
  `composer`, `work`, `recording`, `performer`). A kind has one owner.
- **Ids.** URL-unreserved characters only (`A-Z a-z 0-9 . _ ~ -`, at most 2048),
  so a Ref goes into a path unescaped. An identity that is not such a string
  is packed with `refs.opaque(version, ...)`: compact JSON in unpadded
  base64url, deterministic, unpacked only by the adapter that minted it. No
  provider name appears in a Ref, packed or not; a new payload layout gets a
  new leading version. An id that names something the engine will fetch (a
  podcast enclosure, a remote picture) is also signed with the station's key
  (`shared/identity/signing.py`, `media_paths.signed_id`), so a client cannot make the
  engine fetch a URL of its choosing.
- **Storage identities.** An `item` identifies a recording in an account's
  collection. A `file` identifies exact bytes and is used for file-specific
  search results and playback history. `shared/collection/refs.py` escapes
  historical IDs at the boundary, leaving saved IDs and v0 responses intact.
- **Playlists.** A playlist's id is stored in the library settings,
  `settings.playlist_ids` (name → id), beside `playlist_order` and
  `playlist_covers`. It is assigned when the playlist is created, moves with a
  rename, is dropped with the playlist and is never reused.
  `LibraryMetadata.playlist_id(name)` and `playlist_named_by(id)` translate.
  The name-addressed playlist routes stay as v0.

## Media

Bytes and artwork for a Ref, resolved when the URL is opened
(`shared/api/v1/media.py`):

| Path | Answers |
| --- | --- |
| `GET /api/v1/media/<ref>` | audio, with `Range`: `item` (the account's file or saved preview), `file` (the exact file), `catalog_track` (a preview or described recording), `episode` (the enclosure, streamed through the engine) |
| `GET /api/v1/media/<ref>/artwork` | the picture the engine holds for `item`, `file`, `album`, `playlist`, `catalog_track` |
| `GET /api/v1/media/image/<id>` | a remote picture the engine signed (`media_paths.image_path`), fetched, sized (`?size=`, `?fit=`) and cached |

The path for a Ref never changes and never expires; what it resolves to is
decided when it is opened. The engine writes these paths into its answers
without any credential (`shared/media/media_paths.py`). The base resolves its kinds;
a product registers the kinds it adds with `product_hooks.register_media`.

### The media key

`POST /api/v1/session/media-key` (`session.MediaKeyResponse`) gives the calling
device a key, shown once, for players that cannot send a cookie or a header
(`AVPlayer`, background downloads, car head units, cast receivers). The client
appends it as `?key=` to media paths.

- It identifies its account **only** on `/api/v1/media/…`
  (`hardening._media_key_context`). Anywhere else, including as a bearer
  token, it is nobody. It grants no scope.
- It is bound to the credential that minted it (a session, a paired device, an
  agent token): it stops working when that credential is revoked or expires,
  or the account is disabled. Minting again replaces the previous key.
  Credentials without an account (the trusted-network owner, the legacy admin
  token) cannot mint one.
- The engine stores only its SHA-256 (`media_keys` table). Keys are 256 random
  bits after the prefix `smk_`.
- **No log keeps it.** Every handler on the root logger formats through
  `logging_setup._RedactingFormatter`, which replaces anything matching
  `smk_…` in the finished line (message, arguments, traceback); telemetry
  lines are scrubbed the same way; the WSGI access log is off even in debug;
  unhandled errors log the path without the query string. A reverse proxy in
  front of the engine is the operator's: it must not log query strings.
- Media answers carry `Referrer-Policy: no-referrer` and are never cacheable by
  shared caches.

#### Security review (E4)

| Threat | Mitigation | Residual risk |
| --- | --- | --- |
| A key leaks (screenshot of a URL, a client log, a proxy log) | It reads only that account's audio and artwork; revoking the device or minting a new key kills it | Whoever holds it can play the account's music until then |
| A key is used to read or change anything else | Honoured only on the media path; not an `auth_tokens` row, so the bearer path never sees it; no scopes | none known |
| A key outlives its device | Validity is a join on the live credential row each request | A session key lives as long as the session (its expiry) |
| Guessing a key | 256 random bits; only hashes stored | none |
| SSRF through a forged `episode` or `image` id | HMAC-SHA256 (128-bit tag, per-purpose) over the URL with a per-station key; the URL still passes `assert_safe_http_url` | A URL the engine once signed stays fetchable: that is what keeps a listed episode playable |
| Abuse of previews (`catalog_track` names any video id) | Same rule and rate limit as `/api/preview/stream`, which any signed-in client could already call | The engine fetches and caches a preview on request |
| Key in logs | Redacting formatter on every root handler, telemetry scrub, no access log | A third-party library that writes to `stderr` directly, bypassing logging, would not be scrubbed; none does with request URLs today |

## Pages

A content screen composed by the engine (`pages.Page`,
`shared/contracts/api/pages.schema.json`), drawn by each client with its own
components. Collection screens (songs, albums, playlists, favourites) are not
Pages: clients compute them from Sync. Tool screens (Now Playing, settings)
are native.

| Path | Page |
| --- | --- |
| `GET /api/v1/pages/home` | `home`: the songs added last, the playlists, the shows followed |
| `GET /api/v1/pages/search?q=` | `search`: the catalog search's top result and sections; under two characters, no sections. `&stage=quick` answers at once with the library and the provider results already kept, `partial` while any provider is missing; send the complete request beside it |
| `GET /api/v1/pages/discover` | `discover`: the account's zero-query music recommendations and Release Radar |
| `GET /api/v1/pages/new_releases` | `new_releases`: releases from the listener's Taste Profile, loaded independently of Home |
| `GET /api/v1/pages/podcasts` | `podcasts`: followed shows and directory charts, optionally filtered by `country` and `genre`, or searched by `q` |
| `GET /api/v1/pages/<ref>` | the page about a Ref: `catalog_artist`, `catalog_album`, `show` (`?cursor=` for the next part of a long feed), `podcast_chart_episode` |
| `GET /api/v1/pages/catalog_artist`, `catalog_album`, `show` | compatibility reads for links that already carry a name, provider ID, feed URL or subscription ID |

A Page is a title, an optional header and Sections of Cards:

- **Section**: a stable `id` within its page kind, a `layout` from a closed
  list (`rows`, `rail`, `grid`, `grid_round`, `hero`), `total` when the cards
  are fewer than there are, and the cards. A section with no cards is never
  sent.
- **Card**: a Ref, a title and subtitle (data, such as a song and its
  artist), `artwork` and `playable.media` as media paths, a `date` for the
  client to format, an `index` (a track number), `badges`, and the `actions`
  that apply to its Ref. A recommendation may carry a `note` Message describing
  why it was included. Collection playables include `item_id` for locating an
  existing local copy. Catalog details preserve source attribution and evidence
  used by the existing search and acquisition controls.
- **Messages, not text.** A section's `title` and `note` are Messages:
  `{catalogue, key, params}`, a key in the client's own dictionary (`shell`
  for the base, `main` for Soundsible) with `{name}` placeholders. The engine
  sends no display text it would have to translate; titles that are data (an
  artist's name, a query) are plain strings. A test holds every key the
  builders emit to the English dictionaries.
- **Actions** are verbs from a closed list; the client owns the label, icon
  and gesture, and draws only the ones it implements.
- **Partial.** `partial: true` says a source did not answer and the page shows
  what the others gave.

Discover and New Releases use the same station services as the v0 feeds.
`refresh=1` requests revalidation. A response with `revalidating: true` can
still contain usable shelves. Clients can reread without `refresh=1` for the
result of that build. A recommendation's optional `feedback_ref` and
`feedback_artist_ref` identify targets for feedback independently of the
Card's browse or playback Ref.

Which Ref a card carries: a song the account holds is its collection item
(`item`); a song the catalog lists is a `catalog_track`, either a
preview's video id or the recording's description (title, artist, duration,
identifiers), matched to audio when its media path is opened; artists and
albums are `catalog_artist` and `catalog_album`, packing the name and the
provider id when there is one (`shared/main/refs.py`); a show and an episode
are signed feed and enclosure URLs.

A Page skips a card whose identity exceeds the path budget. Podcast episode
rows beyond that budget still carry feed metadata for existing players, with
no Media URL or action on the v1 Card. Remote pictures beyond the budget use
the client's artwork placeholder.

Builders live in `shared/pages/` (the model and the registry) and each
product's `pages/` package (Soundsible: `shared/main/pages/`). They call
services and return dicts; they import neither Flask nor routes, and no
service imports them (`tests/test_layering.py`). A product registers a builder
by name (`home`, `search`) or by Ref kind.

## Sync

The account's collection in one document (`sync.SyncDocument`,
`shared/contracts/api/sync.schema.json`): what collection screens (songs,
albums, artists, playlists, favourites, bookmarks, followed shows) are
computed from on the device, online or not.

```
GET /api/v1/sync                → 200 the document, ETag W/"<cursor>"
GET /api/v1/sync?cursor=<cursor> (or If-None-Match: W/"<cursor>")
                                → 304 when nothing in it changed
```

| Field | Holds |
| --- | --- |
| `items` | every item the account holds, saves or keeps in a playlist, newest first, with its item Ref |
| `files` | the library's files, in library order, with an item Ref and an exact `file_ref` |
| `albums`, `artists` | optional catalog groups with their canonical Ref, display name and ordered file IDs into `files`; an empty list means the station supports the group and the account has no entries |
| `saved` | the saved songs, their identity keys and the favourite mark |
| `playlists` | `{ref, name, items}` in the account's order; `items` are item Refs. `item_ids` carries the full legacy membership when an import's ID exceeds the path budget. |
| `shows` | the followed shows, each with its `show:` Ref |
| `saved_entities` | the artist and album bookmarks, each with the Ref of what it opens |
| `settings` | the library settings the web keeps (playlist order and covers, …) |
| `cursor`, `revision`, `library_revision` | what names this state |

The cursor changes with any part of the document: the collection, the
library, the artwork and loudness annotations, and the bookmarks. It is taken
before the document is built, so a change that lands meanwhile makes the next
request answer in full, never 304 for a state the client has not seen. The
answer is always the whole document; it is gzipped for a client that accepts
it (5.6 MB for 3,000 songs, 0.36 MB gzipped) and only sent when it changed.
The web acknowledges the cursor after applying the collection and bookmarks.
If a local bookmark edit supersedes an in-flight response, a refresh follows
the edit so the newer station snapshot can be applied.

`/api/library/collection` (v0) answers the same snapshot in the v0 shape;
both are built by `shared/main/collection/sync.py`, which the product registers with
`shared.product_hooks.register_sync`.

The web reads the document when the handshake says the engine serves major 1
(`ui_web/src/lib/contract.ts`), and the v0 reads otherwise: the Android app
carries its own copy of the web bundle, which can be newer than the station.
It sends `X-Soundsible-Contract` only on the handshake and on `/api/v1/`
requests.

## Commands

What a client asks the engine to change (`commands.CommandRequest`,
`shared/contracts/api/commands.schema.json`): a verb from a closed list
applied to a Ref.

```
POST /api/v1/commands/<verb>
Idempotency-Key: 6f1c0e3a-…
{"ref": "catalog_track:…"}
```

| Verb | Ref kinds | What it does | Scope |
| --- | --- | --- | --- |
| `save`, `unsave` | `item`, `catalog_track` | the song in or out of the collection | `library:write` |
| `save`, `unsave` | `artist`, `album`, `catalog_artist`, `catalog_album` | the artist or album in or out of the bookmarks | `library:write` |
| `favourite`, `unfavourite` | `item`, `catalog_track` | the mark on a song; favouriting saves it first, unfavouriting keeps it | `library:write` |
| `download` | `item`, `catalog_track`, `catalog_album`, `episode` | queue the audio: a song, every song of an album the library lacks, an episode | `download:add` |
| `confirm_catalog_download` | `catalog_track` | queue the candidate identified by `download_selection` | `download:add` |
| `subscribe`, `unsubscribe` | `show` | follow or stop following a show | `library:write` |
| `set_podcast_country` | `station:podcasts` | save the account's directory market from `country` | `library:write` |
| `set_autoplay_default` | `station:playback` | save the account's Autoplay default from boolean `enabled` | `library:read` |
| `set_discovery_learning` | `station:discover` | save whether recommendations learn from the account's activity, from boolean `enabled` | `library:read` |
| `reset_discovery_profile` | `station:discover` | clear the account's recommendation history and profile | `library:read` |
| `add_to_playlist` | `item`, `catalog_track` | append the song to the playlist in `playlist` (a `playlist` Ref) | `library:write` |
| `create_playlist` | `station:collection` | create the playlist with `name` and return its Ref in `item` | `library:write` |
| `update_playlist` | `playlist` | rename with `name`, reorder or remove occurrences with `track_ids`, or choose a member's artwork with `cover_track_id`. An empty string or null clears the choice | `library:write` |
| `delete_playlist` | `playlist` | delete the playlist | `library:write` |
| `reorder_playlists` | `station:collection` | replace the account's playlist order with `order` | `library:write` |
| `plan` | `item`, `catalog_track` | the songs that continue from the Ref (`intent`: `radio`, the default, or `autoplay`; `exclude`: up to 200 Refs already queued or played; `limit`: 1 to 24) | `library:read` |
| `not_interested` | `discovery_song` | record negative feedback for the song | `library:write` |
| `less_from_artist` | `discovery_artist` | record negative feedback for the artist | `library:write` |
| `undo_discovery_feedback` | `discovery_feedback_undo` | undo the feedback identified by the command's `undo_ref` | `library:write` |

The answer is `commands.CommandResult`: the verb and Ref, a `status`
(`done`, `unchanged` when it already was so, `queued` for work that runs in
the background, `needs_review` when the engine is not sure which audio is the
song and did nothing), `item` when the command made or touched a collection
item other than the Ref (a catalog song saved or added to a playlist), and
`plan` for `plan`: a `dj.ListeningPlanResponse` whose items each carry a
`playable`, so a client plays them through the media channel without
interpreting the planner's fields. A refusal is `{error, code}` with a 4xx
status; `code` is one of `invalid_command`, `unknown_command`, `unknown_ref`,
`command_not_applicable`, `idempotency_key_required`,
`idempotency_key_reused`, `command_in_progress`, `recording_not_found`,
`no_audio_source`, `download_rejected`, `download_failed`, `stale_download_selection`, `feed_unavailable`,
`plan_failed`, `playlist_conflict`.

A catalog song download that returns `needs_review` may include
`download_candidates`. Each has a `video_id`, `title`, `channel` and an opaque
`selection`. Send that `selection` as `download_selection` with the original
Ref when confirming. Choices expire after ten minutes and are scoped to the
requesting account. A stale selection returns HTTP 409. Request `download`
again to obtain fresh candidates. An older station may omit the candidate list.

When discovery feedback is recorded, the result gives an opaque `undo_ref`.
Send it as the Ref of `undo_discovery_feedback` on the same account. Feedback
returns `unchanged` when learning is disabled. The v0 routes and Commands
share the same account feedback store and invalidation.

Learning Commands use the same account operations as the v0 discovery
settings and profile routes. Reset preserves the learning preference and
invalidates recommendation caches for that account.

The native listening-event input accepts a `session.ListeningEventRequest`
with the verified `account_id`, event name and playback evidence. The station
checks the account against the request credential, then uses the same signal
writer as `POST /api/discovery/events`. A disabled learning preference returns
`{recorded: false}`. A successful write returns `{recorded: true}`. Playback
continues independently of delivery, and the native client drops failed
submissions instead of replaying them after reconnecting.

Playlist updates and deletes carry the exact ordered membership in
`expected_track_ids`. Read `item_ids` when Sync supplies it and otherwise
resolve each member Ref against Sync's item rows to get its `item_id`. A
membership mismatch returns `409 playlist_conflict`. Updated membership can
only reorder or remove existing occurrences. Add songs using
`add_to_playlist`. The stable playlist Ref survives a rename, and the same
service backs the web's existing edit routes.

Reordering the collection carries the complete list of names in `order` and
the ordered playlist names from the editor's Sync snapshot in `expected_order`.
The station checks the expected order under the playlist write lock and
returns `409 playlist_conflict` when the collection changed. The web edit
route and Commands use the same check and persist the same account order.

Pages supply optional `collection_keys` on song Playables and bookmark Cards
and headers. Compare these with the account's Sync keys to project actions
on a catalog result or the currently playing song. The account's library
`artist` and `album` Refs open Pages with their exact local membership.

The engine resolves media and collection targets from the Ref. It takes a
catalog song's title and identifiers from its id, an episode's description
from its feed and an album's tracklist from the catalog. Clients can supply
the name and intended order of their playlists. Show and episode Refs are
signed, so the engine fetches feeds it has already listed.

**Idempotency.** Every command carries an `Idempotency-Key` header: 8 to 128
URL-unreserved characters the client makes up (a UUID). The engine keeps the
first answer for 24 hours, per account (`command_receipts` in the instance
database, `shared/commands/receipts.py`):

- the same key with the same verb and body gets the first answer again,
  marked `Idempotent-Replayed: true`, without running again;
- the same key with another verb or body is refused (`409
  idempotency_key_reused`);
- the same key while the first attempt still runs is refused (`409
  command_in_progress`); an attempt unsettled after ten minutes is given up;
- a 5xx answer is not kept, so the client may retry with the same key.

A Page's Actions map to commands (`shared.commands.ACTION_COMMANDS`):
`start_radio` is `plan`, the others share the verb's name. `open`, `play`,
`play_next`, `add_to_queue`, `share`, `start_dj` and `keep_offline` are
carried out on the device (`DEVICE_ACTIONS`). A test holds every Action a card
offers to a command registered for that card's Ref kind.

Handlers live in each product (Soundsible: `shared/main/commands.py`) and are
registered per verb and Ref kind on `shared.commands`; the route
(`shared/api/v1/commands.py`) only translates HTTP. Handlers call services
(`saved_songs`, `saved_entities`, `playlists`, `catalog_acquisition`,
`podcast_subscriptions`, `download_pump.enqueue`) and import neither Flask
nor routes (`tests/test_layering.py`). The v0 routes for the same changes call
the same services.

## Events

Socket.IO events announce changes and carry live state. Every event either side
emits, and its payload, is in the catalog
(`shared/contracts/events/events.schema.json`): `ServerEvents` names what the
engine emits, `ClientEvents` what a client emits, and `EventAcks` the answer to
each acknowledged event. A payload is one value, or none (`null` in the
catalog).

| Event | Payload | Sent to |
| --- | --- | --- |
| `library_updated`, `favourites_updated`, `saved_entities_updated` | `CollectionChanged {cursor, cover_changed?}` | the account's sockets |
| `downloader_update` | `DownloaderUpdate`: a job's changed fields | the job owner's sockets |
| `downloader_log` | `DownloaderLog {data}` | the account's sockets; instance-wide lines to every socket |
| `discovery_feed_ready` | `DiscoveryFeedReady` | the account's sockets |
| `loudness_updated` | none | every socket |
| `device_updated` | `DeviceUpdated {device, server_now_ms}` | the account's sockets |
| `device_state` | `DeviceState`: one device's playback publication | the sockets watching that device |
| `device_command` | `DeviceCommand {name, args}`, answered with a `DeviceCommandAnswer` | the one socket that owns the device |
| `playback_register`, `watch_device`, `unwatch_device` | client → engine | — |

**An event announces; the channel carries.** A collection event names the
change, and the client reads the change from the sync channel. Its `cursor` is
the sync cursor of the collection after the change: a client whose store
already holds that cursor (it made the change itself, or pulled since) skips
the pull. `null` means the engine could not name it, and the client pulls.
`shared/presence/realtime.py` adds the cursor to every collection event, so no emit site
can leave it out; the cursor only reads, takes no lock, and an event is never
held back for want of one.

The remote-control payloads (`Device`, `DeviceState`, `DeviceCommand`) are
typed at the envelope. The playing track, `live` and `session` keep the shape
the device's player published; [the remote contract](../remote/CONTRACT.md)
describes them.

**Checks.** `tests/conftest.py` validates every payload the engine emits
through `shared.presence.realtime.socketio` in every test, and fails the test at
teardown (emit sites swallow transport errors, so a raise there would be
lost). `tests/test_events.py` holds the catalog and the code to the same
names: every literal event the engine emits or listens for is catalogued, and
every catalogued event is emitted. On the web, `ui_web/src/lib/socket.ts` takes
its payload types from the generated `eventsContract.ts` and fails to compile
when it listens for or sends an event the catalog does not have.

## Design tokens

[`shared/contracts/design/tokens.json`](../../../shared/contracts/design/tokens.json)
is the shared base layer of colours, typography, spacing, radii, strokes,
density recipes and motion timings across platforms.

- **Axes and cascade.** Tokens with an `axis` declare values per mode (`theme`:
  `dark`, `light`, `high-contrast`, `light-high-contrast`; `size`: `compact`,
  `normal`, `large`). A mode that omits a token falls back through the axis's
  ordered fallback list (`light` → `dark`; `light-high-contrast` →
  `high-contrast` → `light` → `dark`).
- **Derived values.** A token may alias another of the same type (`{"ref":
  name}`) or take a colour at a given opacity (`{"alpha": [name, fraction]}`),
  resolved within the same mode when both share an axis.
- **Generator and checks.** `scripts/design_tokens.py` validates the source
  file (names, types, modes, references, cycles) and generates
  `ui_web/src/styles/generated/baseTokens.css` (`--write` / `--check`, guarded
  by `tests/test_design_tokens.py`).
- **Base vs web-only split.** `ui_web/src/styles/tokens.css` imports the
  generated base layer and `ui_web/src/design/motion/motion.css`, keeping only
  web-specific rules: the player stage (`--stage-*`), glass materials, sidebar
  dimensions, shadows, z-index layers, desktop `@media (min-width: 1024px)`
  tightening, CSS `calc()`/`clamp()` recipes and `forced-colors` overrides.
- **Artwork accent vectors.**
  [`shared/contracts/design/accent_vectors.json`](../../../shared/contracts/design/accent_vectors.json)
  pins input/output test cases for `artworkAccent` / `accentRamp` (`ink-on-accent`,
  `accent`, `accent-hover`, `accent-press`, `accent-ink`, `accent-ink-hover`),
  so every platform's artwork-accent implementation matches the web's contrast
  envelope ([artwork accent handoff](../ui/ARTWORK_ACCENT_HANDOFF.md)).
- **Custom theme vectors.**
  [`shared/contracts/design/custom_theme_vectors.json`](../../../shared/contracts/design/custom_theme_vectors.json)
  pins contrast-verified palette derivations from canvas and accent seed colors across
  web (`ui_web/src/boot/customColors.js`) and native iOS (`CustomThemeColor`).
