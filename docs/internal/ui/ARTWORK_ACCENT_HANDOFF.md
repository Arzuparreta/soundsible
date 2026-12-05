# Artwork accents and custom appearance

[PR #593](https://github.com/Arzuparreta/soundsible/pull/593) extends the
shared player and sidebar stage to supply the UI accent palette.

## Artwork

`currentStageArtwork` resolves the displayed player's current thumbnail with
`trackCoverUrl`. It carries its scope, its image cache key and an optional
sample key. Equal engine artwork hashes share a sample across track
revisions. The stage and accent publisher use the same scoped thumbnail
loader. The backdrop still caches its 240 px blur and the palette caches
the color from a single 24 px sample. External images that only support
opaque requests can still be displayed by the backdrop. The engine
placeholder and monochrome samples resolve to the saved theme accent.

The accent follows the displayed artwork through track selection, queue
advance, pause, recovery and DJ handoffs. Late image results only apply to
the current sample key. Fixed mode and enhanced contrast skip sampling.
Forced colors use the system palette.

`accentRamp` derives fill, hover, press, ink, hover ink and on-fill ink
from either the saved custom seed or the artwork sample. `StageAppearance`
publishes the artwork ramp at the document root so the existing semantic
accent roles reach sidebar washes, navigation, lists and player overlays,
including body portals. Track changes leave the saved palette and startup,
system bars and desktop bridge colors intact. TV and the SwiftUI iOS client
own their appearance separately.

## Navigation and player surfaces

The desktop sidebar, touch drawer and bottom navigation use `NavigationLink`
for the destination, current-page state, ink, hover and download indicator.
Each layout owns its orientation and spacing. Bottom navigation restores
subroutes. The sidebar and drawer open the destination directly.

Those surfaces and the floating transport share the stage base and
`StageBackdrop` with the expanded player. The renderer clips the artwork,
veil and grain independently from the controls, so seek feedback and focus
can extend outside the pill. Both player presentations use the normal or DJ
veil from the displayed session. The renderer reuses the scoped thumbnail
and raster cache and defers repainting the wallpaper while the fullscreen
player covers the shell.

## Settings

One appearance group exposes System, Dark, Light and Custom. Custom shows
a single panel for the background and accent. Both sliders use the same
360-degree OKLCH hue scale. Linking is a persistent device-local setting.
A linked edit shifts both hues by the same angle in either direction.
Both swatches update during the gesture and the pair is persisted together
on commit. Exact HEX and native color inputs use the same pair operation.

Global and custom appearance use the same color mode options, OS query,
mode resolver and system change observer. New custom themes follow System.
Legacy saved pairs retain their inferred mode until a color mode is chosen.
Boot and the web and Android runtimes use the same resolver. The desktop
launch bridge receives both bounded palettes for Custom/System so the
native shell can resolve the mode while the WebView starts. Cover colors
are transient.
