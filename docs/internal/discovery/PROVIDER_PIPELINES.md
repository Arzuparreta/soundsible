# Music provider pipelines

Soundsible acquires source evidence in shared services and chooses what to do
with it in the requesting flow. A provider response is independent of the
current account's favourites, queue, local collection and ranking decisions.
Transport caches can therefore be shared within the station where the network
and credential scope permit it.

| Operation | Owner | Consumers |
| --- | --- | --- |
| Search Deezer tracks, artists and albums. Read a track, album or artist by ID. Read an album track page, a discography, a chart, related artists or top tracks. | `shared/providers/deezer.py` | Universal Search, artist and album pages, Home, Discover, Radio, download intake and lyrics metadata fallback. |
| Search MusicBrainz recordings, pausing after repeated failures. Look up an explicit Deezer artist URL relationship. | `shared/providers/musicbrainz.py` | Universal Search and ListenBrainz federation. |
| Search YouTube or YouTube Music. Read a video creator or metadata. | `shared/downloader/youtube/search.py`, `web.py` | Explicit video search, Universal Search, recording resolution and mix fallback. |
| Acquire and score YouTube recording candidates. | `shared/catalog_resolution.py` | Playing or saving a catalog result, downloads by query, favourites, migration, Discover seeds, Radio and DJ. |
| Acquire a YouTube mix by seed video ID. | `shared/related_work.py` | Discover, Radio, Autoplay, continuous Auto/DJ planning and the downloader related route. |
| Read ordered related artists by Deezer artist ID. | `shared/deezer_catalog.py` | Artist pages, the legacy Auto planner and Discover graph hydration. |
| Extract a signed stream and read audio ranges. | `shared/media/preview_streams.py`, `shared/media/preview_cache.py` | Player and DJ preparation, explicit preview and speculative warm-up. Network path and signature lifetime belong to the stream. |
| Read federated signals and send listens. | `shared/scrobble/clients.py`, `shared/main/listening/discovery_federation.py` | Opt-in Discover sources and scrobbling delivery. User recommendations and tokens remain account-scoped. |

Deezer top tracks and related artists use shared request sizes. Smaller consumers
take a prefix. Search's album popularity and album pages use the same first
track page. A short recommendation deadline can decline further quota retries.
Discover reuses identified artists and fresh Deezer graph edges, then applies
its own filters, diversity rules and ranking. Public proxy endpoints remain
compatibility interfaces with their own response contract.

YouTube plain text search shares a public cohort across compatible limits.
YouTube Music retains its own search surface. Both ask YouTube's own API first
(`innertube.py`): 0.3-0.4 s and 2 ms of CPU against 1.0 s and 95 ms through
yt-dlp. yt-dlp answers when that call fails or comes back empty, and when a
caller wants more than 25 rows. A Music row states its performers, album and
length, so the performers count as explicit metadata; only yt-dlp's Music rows
need creator enrichment. The direct search never sends the station's cookies:
no result relies on them and its rows are shared by every account. The yt-dlp
fallback still sends them for plain YouTube.

### Provider rows of Universal Search

`shared/main/catalog/provider_rows.py` keeps what each provider answered to a
query: once per provider, normalised query (case and spacing, not accents) and
requested size, for every account. YouTube's rows also depend on the relay
address. Only public rows go in. The library rows, the ranking and the
ownership badges are worked out for each request.

| Provider | Fresh | Still served | Why |
| --- | --- | --- | --- |
| Deezer songs, Deezer albums | 12 h | 14 days | New releases appear within half a day; the catalogue itself hardly moves. |
| YouTube | 12 h | 5 days | An upload can be taken down, and its row then fails to play. |
| MusicBrainz | 3 days | 30 days | It only corroborates names and is the most rationed source. |
| Empty answer | 60 s | no | Often a provider's bad moment or a half-typed word. |
| Failure | 5 s | no | Both stages of one search see the same failure; searching again asks again. |

Rows past *fresh* are served at once while one background request replaces
them. An empty or failed refresh keeps the old rows. A Deezer album answer whose
listening evidence could not be read is stored as already stale, because that
evidence can decide the top result. It is asked for again after five seconds at
the earliest.

Only the complete answer asks providers. `stage=quick` reads what is kept: a
client sends it for nearly every letter, and Deezer allows about 50 requests in
five seconds.

Requests belong to nobody: they run without an account or a cancellable work
owner, everyone who asks meanwhile joins them, and one that outlives the answer
still stores its rows. At most eight run per provider, and two for MusicBrainz.

The rows survive a restart in `catalog-search.sqlite3` under the cache
directory, with SHA-256 keys and no query text. The file is disposable. It holds
at most 8,000 answers or 32 MB, is written without syncing by
`shared.cooperative.write_behind`, is read on a native thread, and is rebuilt
when damaged. Raise `_ROWS_VERSION` when the shape or meaning of a provider's
rows changes.

An answer waits for the library, Deezer and YouTube: up to 2 s once there is
something to show, up to 6 s otherwise. MusicBrainz gets 0.25 s after they
finish, and nothing when they were all kept already. After three failed
recording searches in a row MusicBrainz is left alone for five minutes, then one
search tries again. That pause applies to the recording search only. Discovery
and Classic lookups keep asking, within the station's one request per second.
Resolution persists raw video candidates with a short empty lifetime and a
longer positive lifetime. Its key represents the submitted text and provider
configuration. Each caller evaluates its own title, duration and recording
evidence. Historical name-only winners are read-only compatibility data for
unidentified requests. A network exception leaves the durable candidate cache
empty. One lookup for a known ambiguous Deezer track can verify release or
collaborator evidence before accepting a matching upload. An unresolved
ambiguity requires review when saving and returns no automatic playback source.

Related-mix reads specify the minimum coverage they require. New misses use a
single bounded cohort of 50 per seed, shared across concurrent clients. Cached
reads return the available cohort so each caller can rank and slice it in the
order its contract requires. Historical short results trigger a refresh when
the requested coverage is deeper. Radio, Autoplay and the downloader wait for
the mix. DJ reads its seeds in a batch and waits within its route budget.
Discover schedules missing mixes in the background. Its compatibility feed
ranks the same rows for the requesting account on both the warm and socket
paths, then applies that request's limit. An account can project partial mixes
from the shared cache when building its own recommendation graph.

Deezer related-artist evidence keeps the provider order, original IDs and
metadata in a shared SQLite snapshot. Requests use cohorts of 20 or 50 and
reuse a covering snapshot within the provider's ten-minute freshness window.
Artist pages and legacy Auto read the original rows. Discover projects those
rows into canonical graph edges and can keep reading its fresh graph even
after the shorter raw snapshot window expires.

Catalog identity keeps credit, artist, recording, release and playback source
distinct. Two names can match while their provider IDs and ISRCs disagree. Search
keeps untagged rows independent when the surrounding groups conflict. An album
inferred from a song requires separate release evidence for its credit. A name-only album request requires a unique title and matching
credit or a unique remaster of that same title and credit.

Reviewed artist aliases are explicit links between IDs with independent
attribution. The official discography of Kase.O identifies both
*El Círculo* and *Camisa de Fuerza*. Deezer issues them under separate artist IDs,
so either identity opens their combined discography. The similarly spelled
*Micha y micha* entry has an independent identity. The aliases preserve the
original provider IDs in recording and release evidence and respect the
[collection identity contract](../audits/COLLECTION_IDENTITY.md).
[Kase.O's discography](https://www.kaseoreal.com/musica) · [Deezer profile 346661](https://api.deezer.com/artist/346661/albums?limit=100) · [Deezer profile 318620741](https://api.deezer.com/artist/318620741/albums?limit=100) · [Credit on Micha y micha](https://api.deezer.com/album/811080221).

The provider tests count transport calls for shared prefixes, two concurrent
recording assessments, and a shallow cached mix reopened by deeper consumers.
These are operation-level savings. Station-wide savings depend on cache hit
rates, search workload and provider availability.

## Recording candidates and account scope

The shared recording comparison uses a normalized ISRC, MusicBrainz recording
ID and Deezer track ID in that order. Comparable evidence takes precedence in
that order. A common portable ID can link different Deezer entries. The
Deezer album ID and track position still describe the particular release. A
YouTube ID describes the video, and an account collection ID describes the
listener's own item.

Search, album pages and Discover use the same Deezer track adapter. Discover
carries the release reference and recording ambiguity into catalog actions.
Its outward track shelves filter exact collection bindings and matching ISRCs.
Album track ownership is applied after catalog lookup using the account's
recording or file evidence. A title or short title can help find a candidate
but cannot certify ownership in either surface.

Generated queues can prefer one audio source among compatible recordings.
Unidentified uploads can still group by normalized artist, title and version.
An upgrade of the playback source preserves the original graph video and
feedback identity. The recording evidence travels into resolution when known.
Exact feedback can follow a shared recording across providers. Text fallback
is available for legacy and unidentified items, while contradictory identified
recordings keep their own signals. Historic signal keys and undo history are
retained.

The raw YouTube mix remains shared. An artist edge inferred from library tags
is computed for the requesting account's one-hop consensus. A video with
competing eligible artist attributions supplies no edge. The upgrade discards
previously persisted YouTube artist edges, whose account provenance cannot be
recovered. Public artist edges and raw mixes are retained. The hub penalty and
two-hop traversal use the public graph.

## Design decisions

| Decision | Rationale and consequences |
| --- | --- |
| Share observations and keep intent at the caller. | The same raw mix supports several independent rankings. Search scores the query and public provider evidence. Discover composes a user feed. Radio and DJ handle session context. Saving and migration have acceptance thresholds, and explicit confirmation selects a video. Scope personalization and writes to the account that requested them. |
| Key candidate acquisition on the provider request. | A text search depends on the query, extraction surface, coverage, cookies and network configuration. Duration, version and explicit provider IDs belong to the subsequent assessment. This lets two edits of a song share the search while retaining different outcomes. Cookie paths and the relay configuration are hashed into search keys. |
| Retain legacy positive resolutions as compatibility evidence for unqualified requests. | Stations already carry historical name-based picks. Keep those playable when a caller supplies only text, and rerank stored alternatives when the request supplies a duration. When an explicit recording ID is available, use current provider candidates. Historical negative entries have no effect on a new acquisition. |
| Store related mixes with the size of the request that produced them. | A successful extraction can return fewer items than requested. Its coverage records what was attempted. Historical rows carry coverage zero and can satisfy a request only when they already contain enough rows. Raw mix acquisition can be shared by an HTTP request, Discover and DJ even if one of them stops waiting. |
| Reuse covering Deezer list shapes. | The artist top and related endpoints return ordered prefixes. Request shapes are shared across commonly used consumer limits. Album search takes its popularity sample from the same first page that supplies track placement to browsing and downloads. The compromise is a larger first response for a small consumer in exchange for fewer operations when several consumers overlap. |
| Treat a release credit as independent from the track performer and the discography owner. | A collaboration can appear on one artist's discography while listing multiple main credits. Prefer release credit evidence. When discography track performers suggest a different credit, read the release details through the shared provider. An unavailable credit can remain empty. A named album URL may carry the expected provider artist ID to resolve a homonym. |
| Require corroboration for otherwise indistinguishable recordings. | IDs and duration are both useful. An ISRC disagreement rules out a merge even when tags match. Distinct Deezer rows with the same visible tags can stay separate even without ISRC in the search payload. Same-name groups receive weak merges only when all groups agree. A short in-process cache shares conflicts already observed in Search or a discography with other entry points. A known ambiguous cut with a guest needs that credit in the upload metadata. A cut with release evidence can use its explicit album. Unresolved version conflicts require review. |
| Keep acquired recordings tied to the exact requested Deezer track. | Acquisition persists the requested track ID on the existing collection item in the same transaction that adds the file. A fresh catalog row can surface that item directly. When a client still has an older row, playback resolution checks the same account binding before asking YouTube. The link needs exactly one current file, survives a file ID repair, and becomes ineligible when the file is removed. An approved alternate stays a personal playback source. It does not feed shared candidate scoring or album tag reconciliation. |
| Link split artist IDs explicitly. | The Kase.O mapping combines two verified provider records. A future mapping needs an independent source that attributes the music from each profile to the same artist, with provider IDs recorded alongside that evidence. Local collection IDs, playlist membership and existing file provenance keep their identities. |

## Diagnostic guide

| Symptom | Trace and discriminating evidence |
| --- | --- |
| Search shows one recording where two are expected. | Compare the raw Deezer track IDs, ISRC where present, full title, duration and album ID. Follow `track_to_catalog_item`, `collapse_duplicates` and `annotate_recording_variants`. If Search received one row, compare the separate provider search results. If it received two rows, inspect the exact keys and whether an untagged result entered a weak group. |
| Play or Save selects the wrong upload. | Keep the precise input `artist`, `title`, `duration`, `external_ids` and `recording_ambiguous`. Compare the raw candidates with the ranked response and `confidence_reason`. Verify whether the supplied ID bypassed the historical winner and whether the upload exposes the requested live, acoustic or collaborator evidence. `ambiguous_recording` and `other_version` explain why automatic playback abstained. |
| A reviewed album download completes but the album cannot play it. | Compare the album row's Deezer track ID with the acquisition request's `identity_keys`. In the affected account's library database, join `collection_keys` on `deezer:<track ID>` to `collection_files` and check for a single file. `owned_recording` on resolve indicates that this file supplies the result. Downloads made before this binding was persisted can only be found when other evidence, such as a saved catalog entry, already links the row to a file. |
| An album is missing under an artist, or credited to a different person. | Compare `search/artist`, `artist/{id}/albums` and `album/{id}` for each provider ID. The first finds profiles, the second is a membership list and the third supplies main credit roles. Check `artist_aliases.py` and the snapshot's member evidence when the discography is linked. For a name-only album request, inspect the exact title group and expected artist ID before using the fallback remaster set. |
| Recommendations make repeated requests. | Compare normalized operation, ID or query, coverage, expiry, provider configuration and user scope. The Deezer transport cache is in process. YouTube candidate and related evidence is in `instance.db`. A 429/provider quota response, an expired snapshot, a different request surface or a context that needs wider coverage can legitimately cause new work. |
| A recommendation is wrong while Search is correct. | Compare the seed's canonical artist or source-video ID, the related provider rows, the feed or plan's selected source pool, and its final rank. A valid provider result can be dropped by owned-music filters, feedback, diversity or work cancellation. Use the affected account when diagnosing those stages. |

SQLite inspection can be done against a read-only copy of `instance.db`. The
following queries show the evidence sizes and expiry without exposing request
text, relay settings, credentials or signed URLs.

```sql
SELECT datetime(expires_at, 'unixepoch') AS expires_utc,
       json_array_length(results_json) AS candidates
FROM youtube_candidate_cache
WHERE json_valid(results_json)
ORDER BY expires_at DESC
LIMIT 20;

SELECT video_id, coverage, json_array_length(results_json) AS returned, last_updated
FROM related_mix_cache
WHERE json_valid(results_json)
ORDER BY last_updated DESC
LIMIT 20;
```

When reporting duplication, count the external operation separately from a
client call, a cache hit, and an in-flight waiter. A YouTube extraction may issue
several HTTP requests. Compare identical scenarios cold and warm before
drawing conclusions about station-wide traffic. Record timeouts and discarded results alongside successful calls to distinguish
fewer requests from lost provider coverage.
