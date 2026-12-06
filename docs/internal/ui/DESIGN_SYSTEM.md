# Web design system

The shared primitives and pattern implementations live in `ui_web/src/design`.
Existing imports from `components/Button`, `components/CoverImage` and
`components/MusicListRowView` are compatibility exports, not competing recipes.

- `Control` keeps native button semantics and defaults to `type="button"`.
  `IconButton` requires a label. `Button` adds the standard visual variants.
- `MediaRow` is the platform-neutral visual row. Browser and native adapters
  supply state and actions. A reused collection slot reads its item through an
  accessor; any local state must follow musical or occurrence identity.
- `ArtworkImage` handles fluid cards, source sets, decode hints and failed-image
  fallback. `ArtworkSurface` handles fixed row slots without a size observer.
  Both consume resolved artwork URLs and the shared identity/fallback helpers.
  File covers request thumbnail variants in rows; full-player artwork is larger.
- `Rail` lays out every album, artist and release shelf: one row of browse
  cards that scrolls sideways, or the browse grid once the shelf is opened
  (`expanded`, "See all"). Each child is one artwork-first card; the rail sizes
  it and keeps it mounted across both layouts. On every input the row runs
  out under the page gutter to the pane's edges, so a card that does not fit
  slides out of view at the edge rather than being cut inside the page. A mouse wheel cannot scroll a
  sideways rail, so on mouse or pen input an arrow appears while the pointer is
  in the outer quarter of the rail on that side and there is more to see that
  way. A press scrolls by whole cards: the card the far edge cuts becomes the
  first one. Touch never shows the arrows. They are outside the tab order and
  the accessibility tree, the way a scrollbar is, because keyboard focus
  scrolls cards into view. Placeholders use `railLayout.rail` or
  `railLayout.grid` so they share the loaded geometry.
- `Section` is every titled block of a browse or entity page: one heading
  size, an optional note under it, and the section's command at the far end
  of the heading line, drawn with `sectionLayout.action`; the command moves
  under the heading rather than break a word. `ExpandAction` is the "See all"
  / "Show less" of a section that folds part of its content away in place.
  `sectionLayout.stack` spaces a page's sections; `sectionLayout.rows` keeps a
  list's text on the heading's edge while the rows' hover surface reaches past
  it. A placeholder that stands where a section will be is a `SkeletonSection`.
- `MediaCardContent` is the inside of every artwork-first card in a `Rail` or
  the browse grid: cover (square, or round for artists), two lines of title,
  one of credit, an optional line of why and a badge. The host element (a
  link on the web, a button on Android) wears `mediaCard.card`; a card whose
  credit holds links of its own lays its link over the card with
  `mediaCard.frame` and `mediaCard.overlay`.
- `Chip` and `ChipGroup` are pressed buttons, not tabs: they slice what the
  page already holds. `ChipGroup` chooses one view among a few (a search's
  result kinds) and wraps onto a second line rather than scroll; a lone `Chip`
  is a filter that toggles (a show's downloaded episodes, the songs of an
  artist or album you own) and shows a check while on. On is the same tint a
  pressed bookmark wears; the accent fill stays with Play.
- `ActionButton`, `IconAction` and `ActionBar` are a page subject's commands:
  primary playback first, then secondary commands, bookmark and options, in
  one row that wraps a closing filter chip under it when full. The bar
  measures itself, so a docked player narrows it as a phone does: secondary
  labels fold into the accessible name below 32em, the primary label below
  21em, in ems of the label size so the thresholds follow the interface size.
  Outside a bar a command keeps its label.
- Every keyboard focus ring is `outline: var(--focus-ring)`, offset by
  `var(--focus-ring-width)` outside the control or its negative inside it.
- A slot (`JSX.Element` prop) that a component both tests and draws is drawn
  through the `Show` callback (`{slot => …slot()}`): reading the prop twice
  builds a second, hidden copy whose effects keep running.
- Row height, artwork and controls follow `--row-h`, `--cover-sm` and
  `--control-h`. Panel fields follow the same density recipe. Loaded browse
  grids and skeleton grids use `--browse-grid-columns` and the browse gap tokens.
- While a route module loads, the shell shows its title and a loading status.
  Once mounted, the route owns its data placeholders. Give each placeholder
  the layout class of its loaded row, toolbar or search split. Keep only
  decorative bones in skeleton CSS. Song and episode placeholders use the
  same mobile layout signal as their loaded rows. Compose skeleton sections
  under one loading status and hide decorative items from assistive technology.
- `SearchField` supplies the density-aware input for every search. Use
  `PageToolbar` (via `ViewHeader` for route roots) for list and page placement.
  The field comes first and grows into the space left by metadata and controls.
  Trailing items wrap when the pane is too narrow. Use the default page gutter,
  or `contained` when the section supplies its own inset. A search with its
  own filters passes them as `filters`, right after the field, with
  `fieldWidth="measure"`: the field keeps a readable width and the filters
  sit beside it, or wrap under it as a whole on a narrow pane.
- Entity pages (artist, album, playlist, podcast) use `EntityHero` and its
  `entityLayout` classes. The header reads in one order: the kind, the name,
  who made it, the facts, then one `ActionBar`. A filter of the page's list
  closes that bar as a `Chip` and wraps under it when the bar is full. Back
  and the filter field are chrome: the touch top bar draws them; on desktop
  they share the row above the artwork, Back at one end and the field at the
  other. The header measures its own width (container queries), never the
  window's. An album's rows leave out the sleeve and the album's own artist
  (`artwork={false}`, `credit` from `albumRowCredit`); an artist's rows name
  the album.
- Routine routes show one page name. On touch it sits left-aligned after the
  leading top-bar control. On desktop the page indicator sits at the foot of
  the pane. Entity pages keep their heading next to their artwork.
- Context popovers, sheets, drawers and dialogs belong to the single overlay
  registry. They share disposal, stacking, navigation dismissal and focus return.
  Popovers retain cursor/control placement and arrow-key navigation. Pass the
  `MenuEvent` through adapters, including Shift+F10; a touch hold has no event
  and opens the action sheet. Selecting an action closes the menu and restores
  its opener before opening the next surface.

## Hierarchy in list panels

- Order the content by the listener's task. Use one vertical scrollport inside a
  panel, with its title and persistent commands above it. A section heading
  earns space when it identifies a different kind of content or a scoped
  action. Use the compact `SectionHeading` in a titled panel.
- Put songs and the collections they belong to on the same artwork and text
  grid. A collection that opens inline uses the `MediaRow` disclosure. Its
  primary control carries the artwork, title, chevron and expanded state.
  Secondary collection actions belong in the row menu. The disclosure belongs
  to the row primitive. The panel owns what expands and how much it mounts.
- Give position, counts and labels space when they help someone navigate or
  act. In a playback sequence the order is already visible. Keep full action
  names for accessibility, put detailed choices inside their control, and
  keep the current song in the player chrome where its transport lives.

## Navigation decision (U4)

Artist and album detail pages are neutral: no primary navigation tab or
sidebar entry claims them (`aria-current="page"` / `aria-pressed="true"`), and
visiting them leaves every section's saved location and scroll state intact.
Back returns to the originating page through browser history (or falls back to
Home `/` for `view=library` and Discover `/search` for `view=discover` on cold
deep links). Desktop sidebar and mobile drawer entries navigate directly to each
top-level destination root (`/`, `/songs`, `/albums`, `/artists`, `/bookmarks`,
etc., climbing to root if already inside a subroute and scrolling to top on
reselection); mobile tab bar entries restore only their own real subroutes
(such as `/playlists/:name`, `/podcasts/:id`, `/settings/:section`, or
`/bookmarks/:kind`) and never absorb Songs, Albums or Artists under Home.

The URL selects the music shown and played in the detail. A library link
opens the listener's tracks, with access to the full catalog from the scope
selector. Changing scope replaces the detail URL in place. Existing entity
links continue to resolve.

On Android, the originating surface stays mounted behind an open detail with no
tab pressed. The detail's Back control returns to that surface and its scroll
position, while selecting any tab closes the detail and switches directly to
that tab.

## Appearance

The [artwork accent and custom appearance handoff](ARTWORK_ACCENT_HANDOFF.md)
describes the neutral and artwork accents, their semantic roles and the linked color editor.

## Enforcement

`npm run design:check` parses JSX and CSS. New raw native controls outside the
primitive allowlist and new literal style debt outside tokens/recipes fail.
The per-file legacy baseline is `ui_web/scripts/design-baseline.json`; removing
debt in one file does not grant another file permission to add it. The gate runs
locally with `npm test` and in CI's `ui_build` job. To reduce the baseline after
a migration, run `node scripts/check-design.mjs --update` and review its diff;
CI never updates it.

`tests/browser/design-system.spec.ts` covers the library's Songs view in dark
and light themes at Compact, Normal and Large on each CI browser profile. Its
reviewed screenshots cover rows, typography, artwork and visible row menus; on
desktop it also measures the shared search field. It checks menu keyboard
anchoring and focus return. These fixture views never contact a real engine or
library.

`Field`, `Select` and `Tabs` were removed with the player's music browser, their
only user. Settings keep their own `SelectRow`.

## Motion

Motion describes what changed. A control gives local feedback, a surface
arrives from its origin, a layout change carries recognizable content to its
new position, and a loading indicator communicates work in progress.

| Role | Owner | Contract |
| --- | --- | --- |
| Control and navigation feedback | CSS transitions and native scrolling | Use the shared durations and curves from `src/design/motion/motion.css`. Keep the actual properties and states on the component. Use `scrollMotion()` for discrete scroll commands. |
| Entrance and repeating status | Shared CSS keyframes | Use `soundsible-enter` for contextual fade or displacement and `soundsible-pulse` and `soundsible-sweep` for recurring indicators. Use `var(--motion-spin-name)` for rotation so CSS Modules preserve the global keyframe name. Components own the offset and visual state. Decorative loops respect `--decorative-animation-state` where their surface can be paused. |
| Circular progress | `ProgressRing` | Give it the measured fraction when available. CSS fills the arc or rotates it while the amount of work is unknown. The same ring serves playback, downloads, imports and offline copies, and stays legible when reduced motion disables rotation. |
| Edge surfaces | `createEdgeSurface`, `surfaceMotion.ts` and `lib/surfaceSwipe.ts` | Pick an edge from the surface's origin. One shared controller owns enter, exit, drag takeover, snap-back, mid-flight reversal and cleanup for the player, mobile bottom sheets and the navigation drawer. The player rises from the footer and descends back to it in both desktop presentations and on mobile. Bottom-sheet drags go down and the navigation drawer goes left. A released drag continues from the finger or settles back in place. |
| Layout changes | `createLayoutMotion` | Capture the painted boxes, apply the layout synchronously, then animate surviving elements into their new boxes using transforms. The owner selects the moving elements. A new change replaces the current animation from its painted position. |
| Animation completion | `playMotion.ts` | Use completion to commit the resting state. Cancel when an interaction supersedes the animation or the owner unmounts. Focus, history and panel readiness belong to the owning surface. |

The player keeps the app painted while opening fullscreen or while a drag
exposes it, and hides `#app` (`data-player-settled`) only after the fullscreen
surface covers the viewport. Docked layout reservation (`data-player-docked`)
is separate from fullscreen occlusion: the shell reserves and releases the
docked column and bottom bar symmetrically at the start of open, close and
presentation switches, without waiting for the column entrance to finish or
reflowing per frame. Both presentations share `createEdgeSurface`, timing,
gesture ownership and the close affordance.

Reduced motion settles spatial changes directly. CSS neutralizes delays
in spatial transitions, and active programmatic animations settle if the
preference changes. Status remains legible in a static form. Native scrolling,
direct manipulation and playback progress follow their own input or clock.
Keep those distinct from decorative loops. The inline boot splash has its own
styles because it paints before the app stylesheet loads.

The inventory covered the web player, shell, overlays, route feedback,
loading and playback indicators, Android's shared web UI and the TV focus
system. Domain-specific cues such as the playback equalizer, staged route
loading, settings highlight and the soft backdrop retain their own recipes.
