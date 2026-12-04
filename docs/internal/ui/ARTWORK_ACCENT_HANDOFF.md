# Artwork accent and custom appearance handoff

Both slices are implemented in [PR #593](https://github.com/Arzuparreta/soundsible/pull/593).
The implementation started from `4c93db25`. Web, installed PWA, desktop
WebView and both Android modes share the player. TV and native SwiftUI iOS
retain their own appearance contracts.

The shared shell distinguishes a cover sample from the saved color pair.
It samples a 24 px canvas using the stage thumbnail loader and keeps the
most recent 48 results in memory. Scope and content changes invalidate the active sample. Two tracks sharing
the same content hash can reuse it even with different revision counters. The loader retries a failed image once while it is still
current and visible. The placeholder fingerprint comes from the same
192 px PNG shipped by the engine's cover route. The editor uses OKLCH
for hue and an independently derived sRGB preview. In Custom/System,
the desktop launch file carries both bounded palettes and an older shell
can still read the flat static palette.

## Intended behavior

The built-in appearance rests on a near-neutral accent. Start with a graphite
ink in light mode and a muted silver in dark mode. Tune the fills and soft
tints with real views open. While audio plays, its cover supplies the accent.
The backdrop keeps its existing layered artwork treatment. The page canvas,
system bars, focus, selection, status colors and brand marks have independent
roles.

**Accent source** is an installation preference with two choices. **Artwork**
uses the playback color and falls back to the neutral accent. **Fixed** uses
the saved custom accent in Custom and the neutral accent in an integrated
theme. With no explicit choice, built-in themes use Artwork and Custom uses
Fixed. An explicit choice survives mode switches and reloads. Artwork samples
live in memory for the current player session. Startup uses the static
appearance appropriate to the saved preference.

| Transport state in Artwork mode | Visible accent |
| --- | --- |
| Idle, user pause, end of queue, failed playback, or unavailable controlled device | Neutral, even when the player still displays a cover |
| First load, or a new track without a current readable sample | Neutral until the track plays and a sample is ready |
| Playing a track with a readable cover | The cover's accent, including podcast artwork when available |
| Seek, buffering, or recovery after the same track has sounded | Keep that track's existing accent. A terminal failure returns to neutral. |
| DJ mix | Follow the outgoing track until the player commits the incoming track at the dominant handoff. Switch once and use neutral if its sample is pending. |

Use the transport's playing state, so mute and volume at zero have no effect
on the accent. Keep the same color across tracks that resolve to the same
artwork and across progress, resize, navigation and player presentation
changes. An artwork edit can change the accent mid-track when its new revision
arrives.

## Slice 1. Neutral and artwork accents

### Playback and image ownership

1. Attach one controller to the [shared player shell](../../../ui_web/src/app.tsx).
   [Android uses the same routes](../../../ui_web/src/mobile/NativePlayerShell.tsx).
   Observe the [displayed player](../../../ui_web/src/stores/player.ts) and its
   [transport phase](../../../ui_web/src/stores/core.ts). The
   [DJ handoff](../../../ui_web/src/stores/dj.ts) already commits the dominant
   track there. Use the same accessor as the rest of the player so remote mode
   follows the device being controlled. Key deferred results to the active
   artwork and player scope, including account or station and remote target
   changes. Drop obsolete results and remove the published values on cleanup.
   Playback position, queue look-ahead and collection rows are outside this
   subscription.
2. Share the thumbnail source and in-flight loader in
   [`stageBackdrop.ts`](../../../ui_web/src/lib/stageBackdrop.ts). The sidebar
   and player currently draw the cover into a cached 240 px blurred canvas
   and perform zero pixel reads. Sample the already loaded image independently
   of the visible blur layers in
   [`ArtworkBackdrop`](../../../ui_web/src/components/ArtworkBackdrop.tsx).
   Start with one small square sample, around 24 × 24 pixels, per distinct
   artwork identity while the document is visible and the source is Artwork.
   Resume from the current playback state after visibility changes. Use a
   deterministic representative hue that favors chromatic areas with real
   coverage. Ignore transparent pixels, cap chroma and use neutral for
   monochrome or unusable samples. Cache the sample or unavailable result in
   a bounded in-memory cache and share in-flight work. Prefer a versioned
   artwork identity for cache hits across tracks. Fall back to the resolved
   thumbnail URL within its current scope, and respect cover refresh signals
   where the platform uses an unversioned URL.
3. Use [`trackCoverUrl`](../../../ui_web/src/lib/media.ts) to keep library
   artwork, previews and provider URLs aligned. Engine artwork has
   [scope and revision metadata](../../../shared/artwork.py), including
   `none-*` for explicit removal. A legacy or unknown cover can still return
   the shipped icon with HTTP 200 from the
   [cover route](../../../shared/api/routes/playback.py#L836). Identify that
   fallback in the same image pipeline, for example by comparing the tiny
   sample with the shipped icon's normalized sample. Verify it with the
   actual response. Android offline artwork is intercepted by the
   [WebView](../../../android/app/src/main/java/com/soundsible/android/MainActivity.kt#L59)
   and station artwork uses its
   [generation-bound resource origin](../../../ui_web/src/mobile/engine.ts).
   Those WebView responses can use `no-store`, so verify shared image loading
   there as well as against the browser cache.
   Handle unreadable pixels from external previews as an unavailable accent
   and preserve existing image rendering. Use the existing request mode and
   promise to keep the network budget at zero additional artwork requests.
   Distinguish a missing sample or an unreadable origin from a transient image
   load failure. Allow the existing image retry or revision change to recover
   the latter.

### Apply the color by semantic role

Use the contrast helpers in
[`boot/customColors.js`](../../../ui_web/src/boot/customColors.js) as the
starting point. Derive and publish the complete artwork accent together
including fill, hover, press, ink, ink on fill and faint washes. A change of
scheme or canvas can recompute these values from the cached sample. The shell
owns publication at the document root because
[`PlayerSurface`](../../../ui_web/src/components/PlayerSurface.tsx) portals
into the body. Map dedicated playback and navigation accent roles to the
static tokens by default. Keep the values inherited where needed and check
where CSS aliases resolve. The general-purpose tokens remain the source for
generic actions and the canvas.

| Surface | Source to update |
| --- | --- |
| Playback buttons, progress and playback controls | `NowPlaying.module.css`, `PlayerSurface.module.css` and `OmniBar.module.css`. Check the compact, docked, fullscreen and DJ views. |
| Current song across routes | The shared `[data-now-playing]` rule in `styles/app.css` and the title ink used by row and result recipes. Keep `[data-playback-selected]` press or pending feedback on the static tokens until the song is current. |
| Selected navigation icon | `NavigationMenu.module.css` and `TabBar.module.css`. Keep the selected background and the existing accessibility and navigation state. |
| Static defaults and startup | `styles/tokens.css`, `boot/startup.css` and `desktop-shell/shell-ui/styles.css`. Replace the fixed orange stage washes with neutral treatments and keep the existing cover overlay. Check TV's aliases to the shared accent and its own playing wash and on-accent ink. Keep its explicit dark palette coherent. |

Keep the contrast envelope on the base, hover, selected and artwork-glass
surfaces. Require at least 4.5:1 on normal text and text on filled actions,
and 3:1 where control and focus cues must distinguish adjacent surfaces.
Use the static contrast treatment for Enhanced Contrast and system colors
for forced colors. Keep transitions to local decoration and honor reduced
motion. Track changes use the runtime publication path. The launch splash,
`meta[name="theme-color"]`, mobile system bars and desktop appearance bridge
continue to consume the static appearance.
[WCAG text contrast](https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum.html)
and [non-text contrast](https://www.w3.org/WAI/WCAG22/Understanding/non-text-contrast.html)
describe the thresholds.

Add the source choice to [Appearance settings](../../../ui_web/src/components/AppearanceSettingsView.tsx).
Keep it separate from the installed `theme` key and
`soundsible:custom-colors`. Use the shared preference flow in
[`colorPreferences.ts`](../../../ui_web/src/lib/colorPreferences.ts) and
[`stores/preferences.ts`](../../../ui_web/src/stores/preferences.ts), with
the corresponding [Android installation flow](../../../ui_web/src/mobile/appearance.ts).
Synchronize explicit preference changes across tabs. Keep the existing
`window.soundsibleAppearance.get()/set()` contract for mode and the saved HEX
pair. Publishing a cover update performs zero persistent writes and native
appearance notifications.

## Slice 2. Two sliders and light and dark variants

1. Replace Tide, Ember, Clay and Sage in
   [`AppearanceSettingsView.tsx`](../../../ui_web/src/components/AppearanceSettingsView.tsx)
   with **Background** and **Accent** range controls and a single
   **Link colors** toggle with a lock icon and announced state. Use
   [`RangeControl`](../../../ui_web/src/design/Control.tsx) for native
   touch and keyboard behavior. Provide a spoken value appropriate to the
   current control, a visible result and optional exact color and HEX inputs.
   Keep reset returning to the existing Tide seed pair. For a first visit,
   start in free mode so an imported or existing pair retains its values.
2. In free mode both sliders control hue independently. Keep each seed's
   chosen lightness and chroma while moving its hue. Exact input can set a
   gray. Give that gray a small default chroma on the first deliberate hue
   adjustment so the slider has a visible effect. In linked mode the
   background slider rotates the pair while keeping the selected hue
   relationship. The accent slider browses
   generated candidates for that background. Start with the same hue,
   adjacent hues in both directions and a muted complementary family.
   Include the current relationship when locking an arbitrary pair so toggling
   the lock leaves the color intact. Unlocking keeps the last visible pair.
   Use OKLCH for hue and chroma, map to sRGB and keep the working polar values
   stable during a drag to avoid cumulative rounding. Harmony is a browsing
   behavior. Contrast is enforced for every output in both lock states.
3. Preview the pair in the editor even while Artwork mode is active. When
   leaving the editor, the selected source resumes control. Commit the new
   pair together on completion of a slider gesture or a valid exact edit.
   Keep pointer input responsive with a local preview and coalesce updates.
   Reuse the current validation and storage behavior, latest edit wins, when
   another tab or automation replaces a draft. Announce both values when a
   linked edit changes both.
4. Add **System / Light / Dark** within Custom. Keep the existing
   outer `custom` mode, device-local HEX seeds and public automation shape.
   Introduce a separate scheme preference. A saved pair with no preference
   continues to use the current luminance resolution and token recipe until
   the user selects a scheme. A new custom configuration starts in System.
   Derive both variants from the same seeds, with a near-light or near-dark
   canvas ramp and contrast-safe foregrounds in each. Keep the derivation
   shared with [the first-paint script](../../../ui_web/src/boot/theme.js)
   and follow OS changes while Custom is set to System. The
   [boot plugin](../../../ui_web/src/boot/plugin.ts) inlines the color module
   and exposes it to the app. Preserve that contract and keep editor-only
   code outside the boot payload.
5. Propagate the static resolved variant through
   [`stores/theme.ts`](../../../ui_web/src/stores/theme.ts) and the
   Android installation adapter. For a desktop Custom/System launch, the
   [Rust resolver](../../../desktop-shell/src-tauri/src/state.rs#L192)
   needs both static shell variants and the saved System preference
   at startup, before the WebView runs. Today it selects one `custom-*` key
   and the [desktop command](../../../desktop-shell/src-tauri/src/desktop.rs#L68)
   caps the flat map at 32 entries. Retain the single-variant payload for
   existing records. Add a validated, bounded two-variant representation
   for System and resolve it against the current OS scheme. Keep the
   [engine fallback route](../../../shared/api/routes/config.py#L64) aligned.
   Match native bars to the selected canvas and scheme.
6. Update the four
   [settings locales](../../../ui_web/src/lib/i18n), the
   [settings search index](../../../ui_web/src/lib/settingsCatalog.ts)
   and the [configuration guide](../../CONFIGURATION.md) as each UI slice
   ships. Keep the guide's documented HEX and persistence behavior accurate.

## Verification before implementation PRs are ready

| Area | Evidence to collect |
| --- | --- |
| Source and races | Exercise one sample for the same cover, rapid A → B → C skips with out-of-order loads, one album across tracks, an edited revision, CDNs with unreadable pixels, the shipped fallback icon, offline artwork, station reconnect and remote-device changes. Assert zero extra artwork requests and zero cover-driven storage or bridge calls. |
| State and perception | Verify the transport table, start and pause, DJ dominance, buffering, compact and fullscreen layout, and cover color with the player panel closed. Review varied warm, cool, monochrome and busy art in light and dark with before/after screenshots. Show a short recording for timing and transitions. |
| Contrast and ownership | Extend [color tests](../../../ui_web/src/styles/customColors.test.ts) for the actual solid and glass material extremes, including fill states and on-fill text. Verify forced colors, Enhanced Contrast, visible stable focus, and distinction between playback, pending clicks and status. Recheck TV defaults. |
| Editor and compatibility | Extend [component](../../../ui_web/src/components/AppearanceSettingsView.test.tsx) and [browser tests](../../../ui_web/tests/browser/custom-colors.spec.ts) for keyboard and touch, lock in both directions, gray and hue wrap, stable seeds, invalid HEX, preview during playback, legacy first paint, reload, OS changes and cross-tab or automation overrides. Replace the removed preset-card assertions. Keep [startup](../../../ui_web/tests/browser/startup.spec.ts), [theme store](../../../ui_web/src/stores/theme.test.ts), [Android appearance](../../../ui_web/src/mobile/appearance.test.ts) and [desktop shell](../../../desktop-shell/shell-ui/theme.test.js) coverage aligned. |
| Cost | Compare feature off and on with the [rendering bench](../../../ui_web/perf/README.md) and a repeatable track-change trace on the same setup. Record request and sample counts, readback and style/paint time, and frame gaps during a list scroll with playback. Include a lower-powered WebView or the ThinkPad X270 before calling device cost verified. No performance numbers are available from the source review. |

Use the repository's full Chromium mobile and desktop runs before opening each
player implementation PR. Let CI cover WebKit and Firefox, verify the latest
remote head, and record the implemented slice in the
[web UI review handoff](../audits/WEB_UI_REVIEW_HANDOFF.md). Exact neutral values,
sample scoring and the candidate range need a visual pass using real artwork.

## Local verification

The production rendering bench exercised a 3.2-second Songs scroll with
playback and one track change during the wheel burst. It used the same
production bundle and fixture, with distinct covers for the two tracks.
Each result is the median run by longest task across three repetitions
on a Ryzen 7 5800X with 6× Chromium CPU throttling and CPU composition.

| Accent source | Complete frames | Dropped | Display gap p95 / max (ms) | Longest task (ms) | Layout / paint (ms) | Thumbnail requests | 24 px reads |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Fixed | 170 / 298 | 0 | 17.2 / 33.0 | 83.2 | 546.6 / 715.9 | 2 | 0 |
| Artwork | 173 / 300 | 0 | 19.2 / 31.7 | 80.1 | 600.5 / 714.5 | 2 | 2 |

Readback in the representative Artwork run took 7.4 ms total (6.1 ms
during the wheel burst). These figures describe the desktop trace. Physical
low-power WebView and Windows measurements remain pending. The shared
appearance and placeholder paths also passed targeted Chromium and WebKit
coverage, and a packaged Android API 36 smoke exercised local artwork
during playback and pause. See the [review media and checks](https://github.com/Arzuparreta/soundsible/pull/593).
