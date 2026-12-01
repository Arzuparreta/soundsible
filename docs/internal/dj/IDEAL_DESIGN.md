# DJ mode: an ideal design

2026-12-01. A design written from first principles, from the intent of the
feature. It does not review the current code and names none of its modules:
it is a reference to compare the code against and to decide what to build
towards. It closes no point of [HANDOFF](HANDOFF.md).

## 1. What the DJ has to do

The DJ turns music the listener points at into one continuous set. It
answers three questions all the time:

1. **What can follow what**: how each pair of songs can be joined.
2. **In what order**: within the material it was given.
3. **When and exactly how**: the execution on the device.

It does not answer which music plays. The sources and the recommender decide
that, and they reach the DJ as input.

Rules that follow from the intent. The design has to guarantee them by
construction, not with checks added afterwards:

- **Measure, do not calibrate.** Only quantities with a unit. No taste weights
  or thresholds.
- **Unknown is not bad.** A song that has not been measured does not compete
  worse than a measured one.
- **Physics decides.** Only what the device can hold is promised.
- **The listener's actions are constraints.** The DJ does not trade them off.
- **Work belongs to whoever needs it now.**
- **Better with more knowledge.** Knowing more about the songs gives better
  decisions without new code.

## 2. Primitives (immutable values)

| Primitive | What it is |
|---|---|
| `Fact` | A measured property of a song over an interval: `{kind, value, unit, span, evidence}`. `kind` is pulse, metre, phrase, section, key, loudness, density or timbre. `evidence` is `measured`, `counted`, `assumed` or `absent`. Absence is a `Fact` too. |
| `Point` | An instant where a change can happen: `{t, level, role, evidence, steady_before, steady_after}`. `level` is beat, bar, phrase or section. `role` is intro, outro, drop, breakdown or none. Derived from `Fact`s only. |
| `Relation` | How two pulses can coexist: `{m, n, rate_out, rate_in}`, meaning m beats of A last as long as n beats of B at those speeds. It may not exist. |
| `Seam` | One way to join A to B: `{exit: Point(A), entry: Point(B), length, relation?, alignment, magnitudes}`. `alignment` is `bars`, `beats` or `none`. `magnitudes` are measured quantities: largest speed change of a deck (%), key distance (Camelot steps), jumps in loudness (LUFS), note density (notes/s) and timbre. At least one always exists: the fade. |
| `Lane` | The automation of one parameter of one deck across the join: `{deck, param, points}`. `param` is gain, low shelf, filter cutoff, echo send, echo delay or speed. |
| `Capabilities` | What a player can physically hold: speed range per deck, whether it can share a speed change between both decks, whether its speed control is reliable, phase budget, shortest ramp, preroll, longest echo delay, and whether it mixes at all. |
| `Event` | What the listener did: `AddSource`, `ChangeSource`, `Request(track, near)`, `Pin`, `Move`, `Remove`, `Avoid`, `Skip`, `Heard`. |
| `Evidence` | What actually happened at a join: executed as planned or degraded, the reason, and the measured timing error. |

"Technique" is not a primitive. A bass swap or a filter blend is the **name**
of a combination of `Lane`s that appears when the measurements call for it
(rule R3). The name serves the interface and the evidence, not the decision.

## 3. Components: each one owns one state and the operations on it

| Component | State it owns | Operations | Shared between |
|---|---|---|---|
| `Knowledge` | `Fact`s per song and per `kind`, each `kind` with its own method version; queue of pending measurements | `facts(track)`, `want(track, by)`; emits `learned(track, kinds)` | every session, device and account with the same audio |
| `TrackView` | The `Fact`s of one song, indexed: regions, beats, bars, phrases, sections | `exits()`, `entries()`, `period(t, span)`, `holds(t, span, tol)`, `snap(t, level)` | every pair evaluation that includes the song; kept per revision of its `Fact`s |
| `Joiner` | Memo: `(revision of A, revision of B, Capabilities class)` → `Seam`s in preference order | `seams(A, B)`, `best(A, B)` | every session; there are few capability classes, so the memo is reused across devices |
| `Sequencer` | None | `order(anchor, pool, constraints)` → `Proposal` | — |
| `Session` | Sources, listener actions, heard songs, epoch, current proposal | `apply(event)`; emits the set of songs that matter now | every device that shows or controls it |
| `Demand` | Who needs what, counted per resource, with a lease | `retain`, `release`; cancels when the count reaches zero | every session |
| `Committer` | The join already fixed and the next one | At `exit − lead(Capabilities)` it fixes the best current `Seam` and hands it to `Decks`. It replaces it if a better one arrives while the incoming deck is still silent. | — |
| `Decks` | Two decks, the output clock, the active `Lane`s | `play(seam)`, `cancel()`; emits `Evidence` and changes of `Capabilities` | — |

Each group of operations lives where the state it reads lives:

- **Pulse operations** (`period`, `holds`, `snap`) read one song's grid: they
  live in `TrackView`.
- **Form operations** (`exits`, `entries`) read phrases and sections: also in
  `TrackView`.
- **Pair operations** (which `Relation`s exist, whether one fits, how much
  drift it accumulates) read two periods and the `Capabilities`: they live in
  `Joiner`.
- **Sequence operations** (insert, move, remove, repair) are not separate
  operations. They are `Event`s on `Session`, and `Sequencer` orders again
  with the new constraints.
- **Execution operations** (media time to output time, applying `Lane`s, speed
  ramps) live in `Decks`, with a single `Lane` interpreter.

## 4. Contracts

```
Sources, recommender         Event (listener)
          │                          │
          │ pool                     ▼
          │                       Session ───────────►Demand
          │                          │                   │ wants
          │                          │ constraints       ▼
          │                          │               Knowledge
          │                          │                   │ Fact
          │                          │                   ▼
          │                          │               TrackView
          │                          │                   │ Point, period, holds
          │                          │                   ▼
          │                          │                Joiner ◄──────────────┐
          │                          │                   │ Seam             │
          ▼                          ▼                   ▼                  │
    ┌───────────────────────────────────────────────────────────┐           │
    │                         Sequencer                         │           │
    └───────────────────────────────────────────────────────────┘           │
                                     │ Proposal                             │
                                     ▼                                      │
                                 Committer ◄── Evidence ──┐                 │
                                     │ Seam               │                 │
                                     ▼                    │                 │
                                   Decks ─────────────────┴─ Capabilities ──┘
```

`Decks` reports `Evidence` to `Committer` and `Capabilities` to `Joiner`.

**Over the network** (station ↔ device) only four things travel:

1. **`Capabilities`**, up: once per session and whenever they change.
2. **`Event`**, up: what the listener did.
3. **`Evidence`**, up: what was executed.
4. **`Proposal`**, down: the sequence and, for each join, its `Seam` with its
   `Lane`s and a reserve `Seam` that can always be executed.

The device knows no music, and the planner knows nothing about the device but
its `Capabilities`. `Decks` has one rule: if what it loaded meets the `Seam`'s
invariants (identity, duration, available speed control), it executes it;
otherwise it executes the reserve.

## 5. Rules the behaviour comes from

- **R1. Enumerate.** `seams(A, B)` combines A's exits, B's entries and the
  `Relation`s that fit the `Capabilities`. Each combination carries the
  alignment that `holds` certifies across the whole join. A fade is always
  added.
- **R2. Prefer without weights.** Lexicographic order on measured quantities:
  1. alignment (`bars` > `beats` > `none`);
  2. evidence of the points (`measured` > `counted` > `assumed`);
  3. the longest length that fits measured structure;
  4. the smallest speed change;
  5. the smallest key distance.
- **R3. Automate by what clashes.** A `Seam`'s `Lane`s are chosen by conflicts
  measured in the overlapping stretch:
  - with a `Relation` → speed lanes that hold the phase;
  - bass present in both songs → a low-shelf exchange;
  - keys more than one Camelot step apart → a filter sweep;
  - no `Relation` but a steady outgoing pulse → an echo at the measured
    period;
  - otherwise → gain only.
- **R4. Order.** First the class of the best `Seam` into each candidate; then
  the continuity distance, each quantity scaled by its spread within the pool
  itself. Unknown does not compete: it keeps its position in the pool's
  neutral order. The listener's actions are hard constraints: fixed
  positions, the window a request must arrive in, bridges allowed.
- **R5. Decide late.** Only the join that `Committer` has just fixed is
  binding. Everything else is a proposal, recomputed on every `learned` or
  `Event`. What the listener sees changes only if it was generated, is not
  pinned and its class improves.
- **R6. Adapt to the device.** `Evidence` showing that a capability fails
  changes the `Capabilities`, and `Joiner` stops producing joins that need it.

How each behaviour follows from these rules, with no code of its own:

| Behaviour | Where it comes from |
|---|---|
| Beatmatch when possible, fade when not | R1 + R2 |
| Entering on the drop, leaving in the outro | `Point`s with a role + R2 |
| Long blend | R2 prefers a longer aligned join when both songs have measured quiet stretches |
| Half/double tempo, 3:2, 4:3 | `Relation` with m:n |
| Echo | R3 |
| Bridge song | R4 allows inserting a candidate where the direct join stays in a worse class |
| Listener request, repair, placement | R4 with different constraints |
| The set improves on its own | R5: every `learned` adds `Point`s and raises classes |
| A device without speed control | `Capabilities` with a range of 0 → R1 produces no `Relation`s |
| Mixing switched off | `Capabilities.mix = false` → only cuts |
| No advantage for cached songs | the pool is fixed outside the DJ; unknown does not compete (R4) |

## 6. What each kind of change touches

| Change | Component changed | Contracts that change |
|---|---|---|
| A new measurement (for example, presence of vocals) | `Knowledge` and `TrackView` | none: it adds `Point` roles or `Seam` magnitudes |
| A new way of mixing | `Joiner` (R3) | none: devices only interpret `Lane`s |
| A new device, or other limits | `Capabilities` values | none |
| A new listener action | an `Event` and its constraint | `Event` |
| A user control | a `Capabilities` field (for example, speed range) or a `Sequencer` constraint | none |

## 7. Open decisions

1. **Where `Session` lives.**
   - On the station there is one implementation, and moving a set to another
     device only changes which `Decks` execute it.
   - On the device, `apply(event)` has to be specified once and executed the
     same way on every platform.
2. **Stability of what is shown.** The rule in R5 limits how much the route
   the listener is looking at can be reordered.
3. **`Capabilities` classes.** The fewer there are, the more of `Joiner`'s
   memo is reused across devices.
