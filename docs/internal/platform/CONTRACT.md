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
| `pages` | content the engine composes: search, catalog artist and album, podcast show, Home | REST |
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
  APKs released before the handshake reach. A request with no contract major is
  a v0 request.
- **v1** and later live under `/api/v<major>/`.
- Within a major only additive changes are allowed: new optional fields, page
  kinds, section layouts, commands, capabilities. Clients ignore what they do
  not know.
- The engine serves the current and the previous major. A new major is cut only
  when the owner decides; it groups every incompatible change pending at that
  moment. The release that stops serving a major carries `impact:major`.
- Compatibility code lives only in the engine: one adapter from the previous
  major to the current services. Apps carry none, and each app speaks one major.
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
  answers `400 {code: "contract_invalid"}`.
- `account` (with its `scopes`), `products` and `capabilities` describe the
  caller. Before sign-in on an engine that requires it they are `null`, `[]`
  and `[]`.

## Capabilities

A capability is a named feature; the vocabulary is the enum
`session.Capability`. Each component declares what it offers in its
`ComponentSpec.capabilities`: the base `remote`, `downloads`, `offline`;
Soundsible `search`, `discover`, `radio`, `autoplay`, `dj`, `podcasts`, `live`,
`lyrics`; Classic `classic`. The handshake lists those of the enabled
components that the caller's scopes allow (`shared/capabilities.py`: `remote`
needs `playback:control`, `downloads` needs `download:add`, everything else
`library:read`). A client shows a control only for a listed capability it
implements, and ignores names it does not know. A test fails when a declared
capability is missing from the schema or a word in the schema is declared by
nobody; adding one is an additive change.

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

- **Kinds.** The base declares `item`, `album`, `artist`, `playlist`, `show`,
  `episode`, `catalog_album`, `catalog_artist`, `station`. A product adds its
  own with `refs.register_kinds` when its component registers (Classic:
  `composer`, `work`, `recording`, `performer`). A kind has one owner.
- **Ids.** URL-unreserved characters only (`A-Z a-z 0-9 . _ ~ -`, at most 512),
  so a Ref goes into a path unescaped. An identity that is not such a string
  is packed with `refs.opaque(version, ...)`: compact JSON in unpadded
  base64url, deterministic, unpacked only by the adapter that minted it. No
  provider name appears in a Ref, packed or not; a new payload layout gets a
  new leading version.
- **Playlists.** A playlist's id is stored in the library settings,
  `settings.playlist_ids` (name → id), beside `playlist_order` and
  `playlist_covers`. It is assigned when the playlist is created, moves with a
  rename, is dropped with the playlist and is never reused.
  `LibraryMetadata.playlist_id(name)` and `playlist_named_by(id)` translate.
  The name-addressed playlist routes stay as v0.
