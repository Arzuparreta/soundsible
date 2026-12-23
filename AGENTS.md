# Repository instructions

- Android port work: read `docs/internal/android/HANDOFF.md` before continuing.
  Development artifacts are not releases. Public alpha requires the documented
  parity and offline-decision gates.

- Engineering resource optimization handoff: read
  `docs/internal/audits/ENGINEERING_HANDOFF.md` before continuing this audit work.

- Architecture review: read `docs/internal/audits/ARCHITECTURE_HANDOFF.md` before
  working on its open points, and update its status table when one closes.

- DJ mode review: read `docs/internal/dj/HANDOFF.md` before working on DJ analysis,
  route ordering or transitions, and update its status table when a point closes.

- Web UI architecture review: read `docs/internal/audits/WEB_UI_REVIEW_HANDOFF.md`
  before working on web UI rendering performance, lists and scrolling, rows,
  menus or the design system, and update its status table when an item closes.

- Remote control (controlling another device's playback, device presence,
  transfer, the agent playback API): read `docs/internal/remote/HANDOFF.md`
  and `docs/internal/remote/CONTRACT.md` before working on it, and update the
  status table when an item closes.

- Discovery, recommendations and music sources: read
  `docs/internal/discovery/HANDOFF.md` before working on the Discover surface,
  recommendation ranking/sources, or discovery UI/flows, and update its status
  table, decision log and iteration log when items change or close.

- Soundsible Classic, the classical music product (composers, works,
  movements, interpretations, classical search, the `soundsible-base` /
  `soundsible-main` / `soundsible-classic` package split, and the playback
  changes a multi-movement work needs): read
  `docs/internal/classical/HANDOFF.md` before working on it, and update its
  status table, decisions, open decisions and iteration log as items change.

- iOS feature work: read [Shared client behaviour](docs/internal/platform/HANDOFF.md#shared-client-behaviour)
  before changing an iOS flow. Start from the existing Soundsible flow across
  surfaces. Reuse its shared product behaviour and put new or changed product
  rules in the shared implementation that the affected clients consume.
  Keep SwiftUI for native presentation and navigation, and use native
  adapters for audio, system integration and offline I/O. Verify the changed
  flow in iOS and the other affected consumers.

- iOS rework (the app's design system, navigation, player, DJ, architecture
  and efficiency on `feat/ios-rework`): read `docs/internal/ios/REWORK_HANDOFF.md`
  before working on the iOS app, and update its status table, decisions and
  iteration log as items change.

- Siri on iOS (App Shortcuts, App Intents, the phrases in `scripts/ios_siri.mjs`):
  read `docs/internal/ios/SIRI.md` before changing it, and update its
  verification table as checks pass.

- iOS app on a real iPhone from Linux (installing builds, driving the app,
  logs, crash reports): read `docs/internal/ios/DEVELOPMENT.md` and use
  `scripts/ios_device.sh`. There is no iOS Simulator on Linux.

- Platform architecture (the engine API's shape and versioning, contracts and
  generated types, what the iOS app, Android, Android Auto and the web share,
  design tokens and strings across platforms, capabilities): read
  `docs/internal/platform/HANDOFF.md` before working on it, and update its
  status table, decisions, open decisions and iteration log as items change.

- README demo GIF (`docs/images/demo-dark.gif` and `docs/images/demo-light.gif`):
  read `docs/internal/showcase/README.md` before regenerating it. The GIF is
  used in three places — Soundsible's `README.md`, the Soundsible landing page
  (`Arzuparreta/soundsible.github.io`), and the maintainer's personal landing
  page (`Arzuparreta/Arzuparreta.github.io`) — so regenerating it requires
  updating all three sites once the updated GIFs land on `main`.

- Documentation has two audiences, kept in two places. `docs/*.md` (directly in
  `docs/`, no subfolders) are user guides: installing, configuring and using
  Soundsible. The Soundsible website publishes exactly these files, and the
  images they show live in `docs/images/`. Everything written for people and
  agents working on Soundsible — architecture, contracts, handoffs, plans,
  slices, audits, measurements, probes and their results — goes in
  `docs/internal/`. Never add a working note directly to `docs/`.

- Everything written in this repository is in English: documentation, code
  comments, commit messages, pull request titles and descriptions, and
  generated reports. This holds whatever language the conversation uses.
  Localized strings for the apps (`ui_web/src/lib/i18n/`, the Android and
  desktop resources) are the only exception.

- Every completed implementation in Soundsible must end with a git commit. The
  user does not create these commits manually.
- Commit only the changes that belong to the completed task unless the user
  explicitly asks to include other working-tree changes.
- All work in Soundsible reaches `main` through a pull request from a branch —
  never commit to `main` directly.
- Opening or pushing a PR does not complete the task. Before reporting it as
  finished, wait for every GitHub check on its latest remote head to complete
  successfully (intentional workflow skips are allowed). Inspect failures,
  fix their causes, commit and push, then wait again for that new head. Local
  validation alone never satisfies this completion gate.
- Remote Codex review is optional, not a merge gate. Review may be performed
  by an agnostic subagent in the current harness, or omitted when appropriate.
  Remote review quotas, account availability, and review-service failures must
  never stop authorized work or require another merge confirmation. Inspect
  any available findings, fix confirmed problems with appropriate validation,
  and record the disposition of dismissed findings. GitHub checks on the latest
  head and the current-base verification remain required.
- Before opening any pull request, fetch its target branch from GitHub and
  verify that the working branch contains that latest remote base. For the
  usual `main` target, run `git fetch origin` followed by
  `git merge-base --is-ancestor origin/main HEAD`. Use the actual remote and
  target branch when they differ; a local `main` or an earlier fetch is not
  evidence that the base is current. If the fetch fails or the ancestry check
  fails, do not open the PR yet. Incorporate the updated base into the task
  branch, resolve any conflicts without dropping either task's changes, run
  the checks appropriate to the combined changes, commit as needed, and push.
  Fetch and repeat the ancestry check immediately before `gh pr create`, and
  ensure the PR's remote head matches the verified local `HEAD`. Do not rely
  on CI to discover that the branch was already stale when the PR was opened.
  The base can still advance afterward: repeat this check before merging and
  after merging another PR into the same base; update and revalidate as needed
  rather than bypassing GitHub's required checks.
- Every pull request carries exactly one impact label, set when you open it:
  `gh pr create ... --label impact:minor`. It answers "what does merging this
  do to someone who upgrades?" — `major` they must act by hand, `minor` a new
  capability that still upgrades cleanly, `patch` a fix, `none` nothing a user
  could observe. Release numbers are derived from these labels, and
  release planning rejects missing or invalid classifications on new merges.
  For external forks, maintainers apply the label during review while
  `release-impact` waits. In-repository branches fail without a label.
- Never write a version number by hand, anywhere. `shared/version.py` declares
  it and `scripts/version_sync.py` propagates it to the desktop manifests;
  releases are cut with `scripts/release.py` (see `docs/internal/RELEASING.md`).
- Never run `npm run build` in `ui_web/`, and never end a turn telling the user
  to rebuild to see their changes. `ensure_ui_dist()` rebuilds `ui_web/dist`
  from the boot sequence and on every page render, so the running engine is
  already serving the current sources. Local checks are `npm test`; CI's
  `ui_build` job covers the bundle.
- Before opening a pull request that touches `ui_web/`, run the **whole**
  browser suite on both Chromium profiles, not only the specs you think you
  touched. CI's `browser` jobs are every spec in `ui_web/tests/browser`, not an
  axe gate, and their red runs have mostly been specs still asserting behaviour
  the pull request changed on purpose. Such a spec fails on every engine, so
  Chromium finds it locally in about two minutes:

  ```sh
  cd ui_web
  SOUNDSIBLE_DEV_ENGINE=http://127.0.0.1:9 npm run dev -- --host 127.0.0.1 --port 4173 --strictPort &
  npx playwright test --project=chromium-mobile --project=chromium-desktop
  ```

  `SOUNDSIBLE_DEV_ENGINE` sends requests no fixture answers to a closed port,
  as in CI, instead of to the engine running on this machine. WebKit — the
  iPhone's engine — and Firefox run in CI on every such pull request and are
  part of its required `gate`; running WebKit here took 10.6 of the 12.6
  minutes the four-profile rule cost. To reproduce a WebKit failure, run it
  against the same dev server from the Playwright image over a read-only
  mount, with one worker as in CI (it times out under parallel load), so it
  leaves no root-owned files in `node_modules/.vite` or `test-results`:

  ```sh
  docker run --rm --network host --ipc host -v "$PWD/..:/work:ro" -w /work/ui_web \
    "mcr.microsoft.com/playwright:v$(node -p "require('@playwright/test/package.json').version")-noble" \
    npx playwright test --project=webkit-mobile --project=webkit-desktop --workers=1 --output=/tmp/results
  ```

  Stop the dev server afterwards. A failing spec is either a regression or a
  test your change made obsolete: say which, and fix it in the same pull
  request.
- Screenshots belong only to UI-aimed pull requests: ones whose purpose is
  what the interface looks like or how it behaves on screen — a new or
  redesigned screen, component, layout, menu, control or interaction. Show
  before/after screenshots in the pull request description; motion or timing
  that stills cannot show gets a short video instead. A pull request that
  touches `ui_web/` for another reason (wiring, a data field, a fix with no
  visible change, tests, refactors, performance) carries none, even when it
  edits a component. The images explain the change to its reviewer and live
  only in the pull request: never commit them to the working branch or
  anywhere under `docs/` (`docs/images/` holds only the pictures the user
  guides show). Push them to the `pr-assets` branch, which is never merged and
  runs no CI, under `<pr-branch>/`, and embed them with a commit-pinned link:
  `https://raw.githubusercontent.com/Arzuparreta/soundsible/<pr-assets-sha>/<pr-branch>/<file>.png`.
  Link a video the same way.
- **The AltStore PAL path has never been executed.** `.github/workflows/ios-altstore-pal.yml`,
  `ios/exportOptions/app-store-connect.plist` and the `--marketplace-id` half of
  `scripts/altstore_source.py` were written from documentation, not from a
  working run: distributing through an EU marketplace needs a paid Apple
  Developer account and there is no account. Passing CI proves nothing about
  them — nothing in CI can run them. Do not describe that path as working, do
  not build on it as though its details were confirmed, and keep the "not
  verified" notices in place until somebody has actually shipped through it.
  `docs/IOS.md` records which line came from which document, and which ones are
  outright guesses. The sideloading path (`ios-build.yml`) *is* verified: it
  builds a real IPA on every run.
