# README device composition

The README combines the existing desktop now-playing and mobile-library
captures from `docs/images/screenshots/`, in matching light and dark themes.
`readme.html` supplies the window frame, phone frame and shadows; the app
screenshots stay intact. A separate status area keeps the phone's rounded
upper corners clear of the library header, with vector signal, Wi-Fi and
battery icons. The library capture retains its original aspect ratio below
that area. No swipe indicator overlays the capture.
The transparent canvas follows the README background.
The phone overlaps the right half of the Songs list, covering some durations
and sitting slightly over the row menus. The sidebar stays fully visible, and
a gap separates the phone from the docked player.

After installing the dependencies in `ui_web/`, run
`node scripts/render_readme.mjs` from the repository root to compose both PNGs
without recapturing the app. Inspect both outputs before committing.
`scripts/refresh_showcase.sh` also regenerates them after refreshing the source
captures. The README selects the light image with `prefers-color-scheme` and
uses the dark image as its fallback, matching the screenshot gallery.

The source captures retain their existing Jamendo music credits in
`ui_web/showcase/CREDITS.md`.

## README demo GIF

`scripts/render_demo_gif.mjs` records `docs/images/demo-dark.gif` and
`docs/images/demo-light.gif` directly from the live web player against the same
offline Jamendo CC-BY catalog, showing search & instant play, endless autoplay,
synced lyrics, Auto DJ mode, and the synced mobile view without overlaid labels.

```sh
node scripts/render_demo_gif.mjs
```

Pass `--theme dark` or `--theme light` to regenerate a single variant.

### Where the demo GIF is used (update all three)

`docs/images/demo-dark.gif` and `docs/images/demo-light.gif` are published in
**three places**. Whenever the demo GIF is regenerated, inspect both outputs
visually and update all three sites:

1. **Soundsible README (`Arzuparreta/soundsible`)**: `README.md` embeds
   `docs/images/demo-light.gif` and `docs/images/demo-dark.gif` directly via
   `<picture>` (`prefers-color-scheme`). Open a pull request labelled
   `impact:none` and merge it into `main` first so the other two sites consume
   committed assets from `origin/main`.
2. **Soundsible landing page (`Arzuparreta/soundsible.github.io`, usually
   checked out beside this repository at `../soundsible.github.io`)**:
   `src/components/HomePage.astro` displays both GIFs from
   `content/upstream/docs/images/`, which `scripts/sync-docs.mjs` imports from
   `Arzuparreta/soundsible`'s `main` branch. After merging to `main`, refresh
   the site snapshot with `npm run docs:sync` (and commit/push if updating the
   checked-in snapshot) or trigger
   `gh workflow run deploy.yml -R Arzuparreta/soundsible.github.io` so the live
   landing page republishes with the new GIFs right away.
3. **Personal landing page (`Arzuparreta/Arzuparreta.github.io`, usually
   checked out beside this repository at `../Arzuparreta.github.io`)**:
   `index.html` embeds local copies at `assets/projects/soundsible-light.gif`
   and `assets/projects/soundsible-dark.gif`. After merging to `origin/main`,
   copy both files from `origin/main` (`docs/images/demo-light.gif` →
   `assets/projects/soundsible-light.gif`, `docs/images/demo-dark.gif` →
   `assets/projects/soundsible-dark.gif`), update the `?ref=<short-sha>` query
   parameter (and `width`/`height` if dimensions changed) on both `<img>` tags
   in `index.html`, and update the provenance table (`Commit de origen`,
   dimensions and review date) in `assets/projects/README.md`, then commit and
   push to publish.

## Social card

`ui_web/showcase/card.html` renders `docs/images/social-card.png` at 1280×640.
It uses the landing header's flat dark background, rounded icon and lowercase
wordmark, with only “self-hosted music experience” below it, kept on one line
at 36px with brighter text for small feed previews. The desktop shell
shows lyrics beside the Songs list. The phone overlaps the Songs rows as in the
README and uses the same mobile-library capture. The dark
desktop-lyrics capture is staged by `screens.spec.ts`.

All three elements fit within the central 1280×480 region, with at least 80px
of horizontal padding. `card.spec.ts` checks these bounds and GitHub's 1 MB
upload limit. This protects the composition against the shorter centered crop
seen in GitHub feeds. The full card and a 360px-wide cropped preview are inspected
before committing.

To refresh only the card and its lyrics capture, run these commands sequentially
in `ui_web/` (the Playwright container used by `scripts/refresh_showcase.sh` keeps
font rendering consistent):

```sh
npm run showcase -- --project=desktop --grep desktop-lyrics
npm run showcase -- --project=card --no-deps
```

The committed PNG must also be uploaded in the repository's **Settings → Social
preview** to replace GitHub's stored image; committing it alone does not update
that setting.
