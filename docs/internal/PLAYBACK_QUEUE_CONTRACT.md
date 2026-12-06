# Playback queue contract

The web player owns one session-local play order made of occurrence-based entries.
The same track may appear more than once; `queueId`, not the track ID, identifies
the occurrence.

## Order

Upcoming playback is always:

1. explicit user requests (`manual`);
2. the active collection (`context`, or an active `radio` runway — never both);
3. generated continuation (`generated`, via Radio or end-of-queue Autoplay).

`Add to queue` appends to the manual lane (FIFO). `Play next` inserts at its
front (LIFO). Both keep the context. Playing a song from an album, playlist,
artist, favourites or the library plays it from its position there and makes
that collection the context; a collection's Play button starts at its first
song. Playing a single result — search, a recommendation, the explorer's
search — makes that song a context of its own: the rest of the results do not
follow, and the previous context does not resume. Every choice of context
starts the selected track immediately, preserves pending manual requests,
replaces the old context, and cancels stale generators.

Shuffle only changes the remaining context order. Clearing the queue from
NORMAL clears pending manual requests, not the active context or generated
continuation. Reordering cannot cross lane or generator boundaries.

### NORMAL presentation

Up next projects the queue into ordered `QueueCollective` sections within one
scrollport via `projectNormalQueue` (`requests`, then `collection` XOR `radio`,
then `autoplay` when active). Compact layouts show the current song in the
mini-player. Fullscreen desktop shows it in the stage. Clear requests acts on
the requests section only. The queue control in the player footer opens the
panel.

- **Autoplay** is a direct binary toggle (`aria-pressed`) in the queue header.
  It is hidden during Radio, podcasts, and remote sessions. When active (by
  session override or account default) and repeat is off, prepared tail
  suggestions (or an inline planning indicator) appear in the **Autoplay**
  section behind any remaining collection. Turning it off drops unplayed
  Autoplay entries for the current session without altering the account's
  `autoplay_enabled` preference.
- **Radio** is a mutually exclusive program source started from a song's
  **Start radio** action. Starting Radio replaces any active collection context
  (keeping explicit manual requests and continuing playback without reloading
  when the seed is already playing) and drops `repeat: 'all'` to `'off'`. It
  renders a dedicated **Radio** section with a `"Based on {title}"` subtitle,
  its planned tracks, an inline planning indicator before the first batch lands,
  and a **Stop** action (`radio.stop` remotely when supported). Stopping Radio
  removes unplayed Radio tracks and sets the session's Autoplay override to
  `false` without changing the account default.
- **Collection** renders its artwork, title, and remaining song count when no
  Radio is active. Finite collections expand in place; the library row opens
  the library. Removing the collection drops its remaining occurrences and
  cancels their pending matches and staged audio while preserving the current
  song and manual requests and ending repeat-all.
- Both Web and Android enforce the same state machine and render the same
  collectives; Android exposes `radio.seed` and `autoplay.sessionOverride` via
  `PlaybackPlugin` and `NormalSessionPolicy`.

### Catalog references in a context

A catalog collection (Deezer album, artist top tracks) keeps every row in its
place. Only the tapped row is matched before playback; the others become
context occurrences with `pendingResolve` and a placeholder id. The player
matches the next few ahead of the current entry, in order, replacing each
occurrence in place. A selection that reaches an unmatched occurrence first
shows it loading, stops the outgoing song, and loads it once matched. An
occurrence the engine cannot match is removed and playback moves on to the
next one; the current song is never removed from under the listener. A match
answering for an occurrence that has left the queue restores nothing.
Unmatched occurrences travel in published sessions and are matched on play.

## Generated playback

- **Server planners** own candidate ranking, diversification, exclusions, and
  final order. Autoplay and Radio use `POST /api/discovery/music/plan`. DJ
  uses `POST /api/discovery/music/dj-plan` for source-driven runway changes,
  `POST /api/discovery/music/dj-place` for local placement in an existing route,
  and `POST /api/discovery/music/dj-repair` to re-seam a route the listener has
  rearranged. The browser never assembles provider pools.
- **Normal playback** owns an orthogonal `NormalSessionPolicy`
  (`{ radio: RadioProgram | null, autoplay: boolean | null }`). When no
  session Autoplay override is set (`null`), it falls back to the account's
  `autoplay_enabled` preference; starting a new collection resets the policy to
  defaults while keeping the confirmed preference warm on Android. Active Radio
  uses planner intent `radio` from its seed recording and excludes Autoplay and
  collection cards; otherwise Autoplay uses intent `autoplay` near the tail of
  a finite queue when repeat is off. Both append behind deterministic entries
  and exclude podcasts. DJ uses its own planner and route.
- The bounded playback snapshot projects `NormalSessionPolicy` through the v1
  session wire codecs (`policyToWireContinuation` / `legacyRadioProjection` /
  `policyFromWire` on web, `NormalSessionPolicy` on Android) so older and
  newer peers stay interoperable.
- **DJ** has two independent, composable facts. A route occurrence will
  sound; a persisted session influence steers generation. The same song may participate
  in both without either fact implying the other. Sources may be tracks,
  selections, filtered views, favourites, playlists, albums or artists.
- Entering DJ over a current track uses that track. Entering with nothing
  playing asks the DJ to choose: it takes a shuffled sample of the listener's
  own music as the first influence — favourites once there are enough of them
  to vary, else the library, else Discover's recommendations — and the planner
  picks the opening inside it, as for music chosen by hand. Music the listener
  chooses before that answers wins. With nothing to open from, the session
  stays empty and says so; its first selected music then starts playback and
  becomes the initial visible influence.
  **Add to session** creates requested occurrences, **Mix into session** adds
  influences, and **Change session** replaces the influences and the runway.
- **A source is one piece of music**: a song, an album, an artist, a playlist or
  the favourites. Collection primary actions in DJ make the collection the
  session's source; they never expand it into requests. Requesting every song of
  a collection stays available by name in its menu, and creates occurrences that
  share one `autoRoute.requestGroup`.
- A source-driven refill samples up to eight songs before reading their audio
  analysis. Transition quality and continuity (notes/s, LUFS, timbre and tempo,
  each scaled by the sampled set's dispersion) order the measured slots.
  Unmeasured songs keep their sampled slots, and a seam out of unmeasured audio
  retains sample order. Analysis availability never changes membership or the
  opening chosen from the most recent source. Plans describe the final adjacent
  pairs for both web and Android.
- **External DJ selection** starts a new session immediately at 0:00, including
  selecting the song already playing. A song becomes the sole source; a whole
  collection becomes one source and opens on its first song. Previous requests,
  sources, exclusions, exploration and route are discarded. A new planner
  session identity and retired handoff callbacks prevent stale answers or decks
  from reviving the previous session. This applies in web and Android.
  External menus do not offer source edits or route placement; those belong to
  the shell. NORMAL song-menu starts retain the continuation contract below.
- Inside the shell, **Change session** and **Start DJ from…** are immediate and generative. They
  commit the new single source, an empty exploration and the next
  `directionRevision`, then drop the old runway: generated entries, bridges and
  grouped requests. Requests made one song at a time (`manual`, or `user`
  without a `requestGroup`) survive with their ids and order; their seams lose
  any cue planned out of a different predecessor. A song chosen with **Start DJ
  from…** that is not playing becomes the next entry, reached by the DJ's own
  transition (measured at once). The runway is then planned as a refill from the
  tail, with the refill's own retries; answers for the old revision are
  discarded.
- Mode is explicit session state. **Play now** is an immediate mix. Podcast and
  Radio requests require confirmation before leaving DJ.
- A song dropped into the route inlet is placed by the DJ among editable gaps;
  a song dropped into a concrete gap is fixed there. Both are real queue
  occurrences, not requests or waypoints. Local placement preserves existing
  occurrence ids and order; any bridge belongs to the placed occurrence.
- Adding or removing a source replans generated runway after the committed
  handoff. User occurrences survive; fixed ones keep their slot. Sources
  accumulate, the most recent one opens a session, and none imposes a hard
  genre or set boundary.
- **Reordering the route never re-plans.** A moved occurrence loses the plan
  entry it can no longer honour, so the seams it disturbed fall back to a plain
  fade. This is the safe reading, not a defect: a listener rearranging their set
  is not asking for the runway to be rewritten underneath them.
- **Repair rebuilds manually edited seams, only on request.** `dj-repair` re-seams the
  route around the songs the listener placed: every user occurrence — including
  a `manual` entry, which is as explicit a request as a dragged one — keeps its
  order *and its depth*, while generated and bridge occurrences between them may
  be replaced, dropped or newly invented. Bridges are the one thing allowed to
  make a route longer; filler never is. A repair answering for a route that has
  since changed is discarded rather than applied, and one that came back missing
  a user occurrence is refused outright.
- Requests with `source_policy: explicit` walk active influences and the separate
  `exploration` context on every plan and bridge lookup. `heard` serves repeat
  avoidance; `seed` anchors the transition. Legacy non-explicit clients keep
  their heard-context behaviour.
- Exploration contains at most four automatic songs that started playing in
  the current `directionRevision`. Pending recommendations, exact requests and
  bridges never become roots merely by being queued or heard.
- **Mix with…** retains exploration. **Change…** clears it as part of the
  change above. Audible blends finish; preserved requests receive cues for
  their actual neighbours.
- Empty plans identify `empty_reason` as `temporary_failure` or `exhausted`.
  Temporary failures retry with backoff. Exhaustion and entirely duplicate
  plans stop retrying identical inputs, including automatic runway checks.
  Changed planning inputs or an explicit Retry permit a new attempt.
- Snapshots persist influences, exploration and direction revision. Legacy
  snapshots without influences use the current track, then the last heard track.
  Missing exploration starts empty; unproven historical tracks are not promoted.
- Leaving DJ discards generated branches and bridges. User route occurrences
  survive as ordinary manual queue entries.
- **The committed handoff** is the one upcoming entry DJ has already
  loaded and cued. It survives additive replans, and manual insertions land behind
  it rather than in front of it. Source and request changes are debounced
  and source changes rewrite only the runway past that point — a session can be steered at any
  moment without disturbing the mix that is already prepared.
- DJ's plans are **chained**: an entry's transition records which track
  its cue was planned out of, and a refill continues the route from the tail of
  what survives. A cue whose origin does not match what is playing is never
  performed.
- **Measured sections place the handoff.** The server chooses an outro start
  or a blend ending at a breakdown, inside both players' playback window. It
  can shorten the overlap to fit a late outro. With a predictable pulse, the
  incoming drop may finish the overlap on an outgoing phrase boundary, using
  the executed playback rate and a 5 ms alignment tolerance. Missing or
  unusable sections retain the ordinary phrase/intro cues. The server applies
  the players' 25% overlap limit before this alignment; clients execute these
  cues without reading section labels. A followed or unknown pulse
  (`tempo_confidence <= 0.6`, the analyser's ceiling for a locally followed
  grid) uses a structural or safe fade at normal speed, even with confident
  tonality. This does not alter live playback-rate correction.
- **Echo timing is server-owned.** An echo cut includes `echo_delay_seconds`,
  one measured outgoing beat in media seconds near `out_cue`. Web and Android
  convert it to output time with the outgoing deck's actual playback speed.
  It requires analysed audio, a measured grid and `tempo_confidence > 0.6`;
  otherwise the server chooses a structural fade. Missing or invalid delays
  from older plans produce a dry fade, never a fixed guessed delay. Android
  preserves the field when exporting a session to another device. The web
  graph compensates the feedback render quantum so later repeats stay on the
  beat; native PCM uses an integer sample delay. Wet/feedback gains and the
  automatic profile's choice of techniques are unchanged.
- **Every handoff resolves.** Nothing fades until the incoming deck is sounding,
  and the outgoing song's `ended` always decides what follows: an incoming deck
  that is already sounding takes over; one that cannot play fails the handoff and
  the next entry follows; anything else — cued, buffering or stalled — is
  released as the staged deck and taken over by the ordinary gapless handover,
  which owns start-up supervision and stall recovery. The mixer settles each
  `ended` once, so the store never sees one boundary twice. An incoming deck
  that ends before the handoff, or whose clock stops for four seconds during an
  audible blend, is given up (the outgoing song keeps playing) or, once it owns
  the programme, finished and recovered like any stalled song. A song handed
  over by a blend carries a playback attempt like a loaded one.
- **Next in DJ is never a no-op.** It finishes an audible blend, blends in a
  ready incoming deck, or hands an unready one over the ordinary way.

Async results carry generation identity and may not attach to a newer playback
session after cancellation.

## Scope

This queue is deliberately client-session state. Account settings such as
Autoplay are persisted by the Station API, but queue occurrences are not synced
between browsers or restored as a server queue.

A **Change session** cancels a prepared, still silent handoff. It never cancels
an audible blend or resumes paused audio.

## Song actions

Each upcoming song in the NORMAL queue has a visible ⋯ menu. The current
song has its menu in the player stage. Song menus offer applicable collection
actions such as saving, downloading, favouriting, editing metadata, adding to
playlists, sharing, artist and album navigation, recommendation feedback, and
playback on another device. Right-click and mobile long press also open the row
menu. Queue movement and removal identify the occurrence by `queueId`.
Collection actions preserve its place when a download lands.

**Play on device** sends a portable element through the account-scoped server
to the chosen device's Socket.IO room. The command accepts a bounded `track`
descriptor as well as the legacy `track_id`: library files use canonical library
metadata, previews carry their video identity, unresolved catalogue songs carry
`pendingResolve`, and streamed episodes carry their enclosure and episode/feed
identity. The destination uses its ordinary player to resolve the catalogue or
mint a fresh podcast token. Resolved media URLs, tokens, file paths and queue
ownership are not forwarded. A new selection clears the destination's stored
session; pause/resume and whole-session handoff retain their existing contracts.

The action is also available from saved/catalogue song menus and podcast episode
menus. Sending an independent element does not modify the sender's DJ session;
DJ route occurrence menus retain their restrictions. The success message confirms
acceptance of a request, not audible playback. If a browser rejects startup with
`NotAllowedError`, the selected element remains paused with the existing tap-to-play
hint, instead of retrying or skipping it as a failed stream.

DJ Route rows expose the same collection controls and metadata editing for local
files alongside the route's own session actions. A cued handoff retains its
collection menu; route actions that would invalidate that committed transition
remain unavailable. Deleting a file is kept out of the route menu because it
would bypass the route's occurrence bookkeeping.
