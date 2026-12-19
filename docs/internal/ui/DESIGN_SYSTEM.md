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
  it and keeps it mounted across both layouts. A rail card is one column of
  the grid it opens into, so at rest the row holds whole cards from gutter to
  gutter, on every input, and opening it does not resize them. A mouse wheel cannot scroll a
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

## Platform-neutral primitive catalog (Web ↔ SwiftUI)

What the Solid web UI and the SwiftUI app (`SoundsibleDesign`) share is the
primitive vocabulary, anatomy, states and accessibility semantics — never
translated JSX. Every primitive reads the generated tokens from
[`shared/contracts/design/tokens.json`](../../../shared/contracts/design/tokens.json).

### Layering rule (iOS 26)

- **Content primitives** (`SoundsibleDesign`) use the shared primitive names
  and design tokens (type scale, spacing, radii, strokes, artwork gradients,
  semantic inks, accents and artwork accents). Where a primitive name would
  collide with SwiftUI or Foundation (`SwiftUI.Section`), SwiftUI adds a
  `View` suffix (`SectionView`), matching the `PageSection` rule in
  `SoundsibleContract`.
- **Chrome and system interactions** stay native to iOS 26 (see [Q2](../platform/HANDOFF.md#decisions)):
  Liquid Glass `TabView` with `.tabViewBottomAccessory` for the mini player,
  `NavigationStack` bar and back control, `.searchable` in toolbars, native
  `.contextMenu`, `.swipeActions`, `Menu`, `.sheet`, `.confirmationDialog`,
  `.alert`, and `ContentUnavailableView`.
- **Large lists** on iOS use lazy SwiftUI containers (`List`, `LazyVStack`,
  `LazyVGrid`) with off-main-thread artwork decoding (`CGImageSource` /
  `ImageIO`) rather than rendering full collections eagerly.

### Primitive anatomy and mapping

| Primitive | Parts & Slots | States | Accessibility | Web (`ui_web/src/`) | SwiftUI (`SoundsibleDesign` / system) | iOS idiom / divergence |
| --- | --- | --- | --- | --- | --- | --- |
| `PageView` | Optional `EntityHero` header; vertical stack of `Section`s by `PageSection.layout`; optional partial-results `Notice`; cursor pagination footer | loading (skeleton sections), partial, failed (`LoadFailed`), loaded, loading-more | One scrollport; heading hierarchy starts at `h1` (`EntityHero` or page title) followed by `h2` sections | `shell/Page.tsx` (`Page`, `PageView`, `PrimaryScroll`) + W2 Pages renderer | `PageView` (`ScrollView` / `List` + `SectionView`) | Routes `.rail`, `.grid` and `.gridRound` card shelves through `Rail` + `MediaCard` (decoupling round artwork geometry from shelf collapse); navigation title and back affordance sit in `NavigationStack` chrome rather than an inline bar. |
| `Section` | Heading (`h2`/`h3`), optional leading icon, optional note, optional trailing action (`ExpandAction` / link), body slot; skeleton variant (`SkeletonSection`) | collapsed / expanded (when `ExpandAction` is used), loading | `aria-labelledby` links section to heading (`tabindex="-1"` on web); action names the section | `design/Section.tsx` (`Section`, `SectionHeading`, `ExpandAction`) | `SectionView` (avoiding `SwiftUI.Section`) | Uses header HStack with `.headline` / token sizing and trailing plain/bordered action button. |
| `MediaRow` | Optional `Artwork` (square or round, scrim for busy/download `ProgressRing` or favourite heart), title, optional `index` + `subtitle` + `annotation` (detail prioritised over annotation), optional `primaryAction`, optional `HoldingButton`, trailing overflow `⋯` or disclosure chevron | default, active (`now-playing`), pressed/requested, busy/downloading, disabled, editing | Primary hit target announces title + subtitle + annotation + status; overflow button is a separate sibling control (`More: <title>`); Shift+F10 / context menu on web | `design/MediaRow.tsx` (desktop sibling `design/ListRow.tsx`) | `MediaRow` | Tap activates primary action; `.contextMenu` on long-press; `.swipeActions` for queue/favourite/save; trailing ellipsis `Menu` kept visible for discoverability and VoiceOver. |
| `MediaCard` | Square or round (`grid_round`) `Artwork` with optional corner badge (`New`), 2-line title, 1-line subtitle, optional note and extra status | default, pressed, focused | Whole card is one interactive link/button; overlay link layout when credit has nested links on web | `design/MediaCard.tsx` (`MediaCardContent`, `mediaCard`) | `MediaCard` (`Button` / `NavigationLink`) | `.contextMenu` on long-press exposes secondary `Card.actions` without cluttering the tile. |
| `Rail` | Horizontal shelf of `MediaCard`s with container-sized columns; expands in place to browse `grid` when toggled | `rail` (horizontal), `expanded` (grid); pointer edge-arrows on desktop web | Edge arrows are out of tab order and accessibility tree on web; keyboard focus scrolls cards into view | `design/Rail.tsx` (`Rail`, `railLayout`) | `Rail` (`ScrollView(.horizontal)` + eager `HStack(alignment: .top)` with `.scrollClipDisabled()`, or `BrowseGrid` / `LazyVGrid` when expanded) | Shelf size is bounded at rest (`rail`), so an eager `HStack` preserves intrinsic multi-line title height without clipping; touch omits desktop edge arrows and uses direct horizontal scroll with `.scrollTargetBehavior(.viewAligned)`. |
| `EntityHero` | Artwork (normal or compact, square or round), `kind` eyebrow, `title`, `credit`, dot-joined `meta` facts, `ActionBar`, optional trailing filter `Chip` | loading (`EntityHeroSkeleton`), loaded, compact | Header landmark; `title` is `h1`; artwork/title menu trigger announces options | `shell/EntityHero.tsx` (`EntityHero`, `EntityMenuCover`, `entityLayout`) | `EntityHero` | Web's desktop top row (Back + search field) is omitted on iOS: `NavigationStack` owns Back and `.searchable` owns the filter field. |
| `ActionBar`, `ActionButton`, `IconAction`, `BookmarkButton` | Primary command (`tone: primary`, `--accent` + `--ink-on-accent`), secondary commands, round icon commands (`BookmarkButton` pin, overflow `⋯`), wrapping trailing filter `Chip` | default, busy (`ProgressRing`), pressed (`aria-pressed`), disabled | Every button carries its full label regardless of visual folding; bookmark announces save/remove intent | `design/ActionButton.tsx`, `design/BookmarkButton.tsx` | `ActionBar`, `ActionButton`, `IconAction`, `BookmarkButton` | Web folds labels by container em-width (`32em` / `21em`); iOS adapts via SwiftUI layout/toolbar and native `Menu` for overflow. |
| `Chip` & `ChipGroup` | Pressed toggle button with leading check icon when selected, label, optional count | `pressed: true \| false`, disabled | `aria-pressed` (not tabs); `ChipGroup` has `role="group"` + group label | `design/ChipGroup.tsx` (`Chip`, `ChipGroup`) | `Chip`, `ChipGroup` (`WrappingChipLayout` or `ScrollableChipBar`, `Button` with `.accessibilityAddTraits(.isSelected)` when pressed) | Same wrap-and-pill semantics (`ScrollableChipBar` for single-row filter bars without checkmarks); accent/active tint matches `BookmarkButton` rather than primary Play fill. |
| `HoldingButton` | Fixed-size 4-state slot: `+` (`unsaved`), download arrow (`streaming`), `ProgressRing` (`downloading`), disabled `✓` (`owned`), optional `framed` style in `ActionBar` | `unsaved`, `streaming`, `downloading` (with `0..1` or indeterminate progress), `owned` | Distinct accessible label per state; `owned` is disabled so removing stays in the overflow menu; stops row click propagation | `design/HoldingButton.tsx` | `HoldingButton` | Fixed frame prevents row jitter across state transitions; `.buttonStyle(.plain)` inside `List` rows so tapping it does not activate the row. |
| `ProgressRing` | Circular track + arc from `progress-ring-width` (`2pt`) | determinate (`0..1`), indeterminate (spinning), reduced-motion static cue; tones `default`, `download` (`--download-ink`), `on-accent` | `progressbar` with `aria-valuenow` or `status` when `label` is set; `aria-hidden` inside labelled buttons | `design/ProgressRing.tsx` | `ProgressRing` (`Canvas` / `Circle().trim`) | Uses `timeline` / `withAnimation` when Reduce Motion is off; falls back to a static partial arc when `accessibilityReduceMotion` is enabled. |
| `Artwork` | Deterministic gradient from `seed` (`coverGradient`), async decoded bitmap, square or circular mask, optional scrim overlay (`artworkScrim`) | missing/placeholder, loading, loaded, failed (stays gradient) | Decorative inside labelled rows/cards; explicit `alt` only when standalone | `design/Artwork.tsx` (`ArtworkImage`, `ArtworkSurface`), `shell/CoverImage.tsx` | `ArtworkView` | Off-main-thread image decode (`CGImageSource` thumbnailing) and in-memory/disk cache keyed by stable `/api/v1/media/<ref>/artwork` URLs. |
| `Tag` & `Notice` | `Tag`: compact classification/provenance pill (`neutral`, `accent`, `info`, `success`, `warning`, `danger`). `Notice`: status callout with optional title + body (`neutral` or semantic tone) | tone variants | `Notice` uses `alert` for `warning`/`danger` and `note` otherwise; `Tag` text is inline content | `design/Tag.tsx`, `design/Notice.tsx` | `StatusTag`, `NoticeBanner` | Same token pairs; concise inline pill and callout container. |
| `EmptyState` & `Skeleton` | `EmptyState` / `LoadFailed` (status glyph, message, optional retry button); `SkeletonRegion`, `SkeletonHeading`, `SkeletonRows`, `SkeletonSection` | idle, loading, failed | `EmptyState` is a polite status region; decorative skeleton bones are hidden from screen readers under one loading status | `shell/EmptyState.tsx`, `design/Skeleton.tsx` | `ContentUnavailableView` (system), `SkeletonBone` / `.redacted(reason: .placeholder)` | iOS uses `ContentUnavailableView` with retry `Button` for empty/error states and token-tinted `.redacted` placeholders for loading. |
| **Chrome & Overlays** | Navigation shell (`Sidebar`, `AppBar`, `TabBar`, `NavDrawer`, `OmniBar`); search (`SearchField`, `PageToolbar`, `SearchReveal`); overlays (`ActionMenu`, sheets, dialogs); base buttons (`Control`, `Button`, `IconButton`) | collapsed/expanded, scrolled, open/dismissed, focus-restored | Single overlay registry and focus return on web; `Esc` / back dismissal; native accessibility focus management on iOS | `shell/Sidebar.tsx`, `shell/AppBar.tsx`, `shell/TabBar.tsx`, `shell/OmniBar.tsx`, `shell/SearchField.tsx`, `design/PageToolbar.tsx`, `design/ActionMenu.tsx`, `design/Control.tsx`, `design/Button.tsx` | `TabView` + `.tabViewBottomAccessory` + `NavigationStack` + `.searchable` + `.contextMenu` / `Menu` / `.swipeActions` / `.sheet` / `.confirmationDialog` / `.alert` + `Button` (`.buttonStyle(.glass)` on chrome) | System-native iOS 26 Liquid Glass chrome replaces web CSS glass/sidebar/drawer/search-reveal mechanics; `PageToolbar` filters map to `.searchable` scopes or inline `ChipGroup`. |
| Settings rows | Leading toned glyph tile, title, optional subtitle, trailing value, toggle or disclosure chevron; grouped in sections with a caption | default, pressed, disabled, destructive action | Whole row is one control; the toggle or value is announced with the title | `shell/SettingsRows.tsx` | `SettingsRow`, `SettingsNavigationRow`, `SettingsToggleRow`, `SettingsValueRow` | Rows sit in a native grouped `List` with token canvas and row chrome; navigation uses `NavigationLink` instead of anchors. |
| Player surface | Artwork backdrop, mode switch (Normal / DJ), title block, scrubber, transport (`PlayerGlyphButton`, `PlayerPlayButton`), dock that opens the Lyrics and Queue panels inside the surface; mini player capsule | playing, paused, buffering, DJ active, panel open | Scrubber is adjustable with the position and duration; mode switch is a two-option control; transport buttons carry their action names | `shell/NowPlaying.tsx`, `shell/PlayerStage.tsx`, `shell/PlayerCompactDock.tsx`, `shell/PlayerMiniHeader.tsx`, `main/components/AutoMode.tsx` | `PlayerBackdrop`, `PlayerModeSwitch`, `PlayerScrubber`, `PlayerGlyphButton`, `PlayerPlayButton` | Now Playing is a sheet; the mini player lives in `.tabViewBottomAccessory`; volume and route use the system `MPVolumeView` and `AVRoutePickerView`. |

### Engine `SectionLayout` mapping

Every `PageSection.layout` in [`pages.schema.json`](../../../shared/contracts/api/pages.schema.json) maps to one section body on both platforms:

| `PageSection.layout` | Web renderer | SwiftUI (`SoundsibleDesign`) | Notes |
| --- | --- | --- | --- |
| `rows` | `Section` + `MediaRow` list (`sectionLayout.rows`) | `SectionView` + `LazyVStack` (or `List`) of `MediaRow` | Vertical list of tracks, episodes, or entity rows. |
| `rail` | `Section` + `Rail` of `MediaCardContent` (toggles to grid via `ExpandAction`) | `SectionView` + `Rail` (horizontal `HStack`, toggles to `BrowseGrid` / `LazyVGrid`) | Square artwork browse shelf with optional in-place expansion. |
| `grid` | `Section` + `railLayout.grid` of square `MediaCardContent` | `SectionView` + `Rail` (square `MediaCard`; `expanded` unless collapsed via `isSectionExpanded`) | Responsive multi-column grid using `--browse-card-min` / `--browse-card-gap` density. |
| `grid_round` | `Section` + `railLayout.grid` of `round` `MediaCardContent` | `SectionView` + `Rail` (circular `MediaCard`; carousel at rest when collapsible, circular `BrowseGrid` when expanded) | Circular tiles for artists, composers and performers, decoupling cover shape from rail/grid folding. |
| `hero` | `Section` + featured `MediaCardContent` / hero highlight card | `SectionView` + featured hero card | Single prominent top-result or featured release card. |
| *unknown value* | Fallback to `rows` | Fallback to `rows` | Forward-compatibility rule ([Q5](../platform/HANDOFF.md#decisions)): new layouts within a contract major never break older clients. |

### Engine `Action` verbs and placement

All 16 verbs in `pages.Action` map consistently across platforms (`shared/commands/__init__.py` defines the split between device execution and `POST /api/v1/commands/<verb>`):

| `Action` | Handled by | Capability gate | Primary / inline placement | Secondary placement (Web / iOS) |
| --- | --- | --- | --- | --- |
| `open` | Device navigation | — | Card / non-playable row primary tap | `ActionMenu` / `.contextMenu` |
| `play` | Device `Program` | — | Playable row tap; `ActionButton` (primary) in `EntityHero` | `ActionMenu` / `.contextMenu` |
| `play_next` | Device `Program` | — | — | `ActionMenu` / `.contextMenu` & leading `.swipeActions` |
| `add_to_queue` | Device `Program` | — | — | `ActionMenu` / `.contextMenu` & leading `.swipeActions` |
| `start_radio` | `POST /api/v1/commands/plan` (`intent: "radio"`) | `radio` | Secondary `ActionButton` on track/seed hero | `ActionMenu` / `.contextMenu` |
| `start_dj` | Device `Program` + DJ plan | `dj` | Secondary `ActionButton` where applicable | `ActionMenu` / `.contextMenu` |
| `save` | `POST /api/v1/commands/save` | — | `HoldingButton` (`unsaved`) on songs; `BookmarkButton` on artist/album | `ActionMenu` / `.contextMenu` & `.swipeActions` |
| `unsave` | `POST /api/v1/commands/unsave` | — | `BookmarkButton` toggle on saved artist/album | `ActionMenu` / `.contextMenu` (never on `HoldingButton` `✓`) |
| `favourite` | `POST /api/v1/commands/favourite` | — | — | `ActionMenu` / `.contextMenu` & trailing `.swipeActions` |
| `unfavourite` | `POST /api/v1/commands/unfavourite` | — | — | `ActionMenu` / `.contextMenu` & trailing `.swipeActions` |
| `download` | `POST /api/v1/commands/download` | `downloads` | `HoldingButton` (`streaming`) on playable; `ActionButton` on album | `ActionMenu` / `.contextMenu` |
| `keep_offline` | Device offline store | `offline` | — | `ActionMenu` / `.contextMenu` |
| `add_to_playlist` | `POST /api/v1/commands/add_to_playlist` | — | — | `ActionMenu` / `.contextMenu` (opens playlist picker sheet) |
| `subscribe` | `POST /api/v1/commands/subscribe` | `podcasts` | `ActionButton` / `BookmarkButton` on show hero | `ActionMenu` / `.contextMenu` |
| `unsubscribe` | `POST /api/v1/commands/unsubscribe` | `podcasts` | `ActionButton` / `BookmarkButton` toggle on show hero | `ActionMenu` / `.contextMenu` |
| `share` | Device share sheet | — | — | `ActionMenu` / `.contextMenu` (`ShareLink` on iOS) |
