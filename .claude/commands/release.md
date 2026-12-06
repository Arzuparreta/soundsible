---
description: Cut a Soundsible release from the impact labels of what has merged
---

Release Soundsible. The version number is derived, never invented: it comes
from the `impact:` labels on the pull requests merged since the last tag.

$ARGUMENTS may contain `--rc` (cut a release candidate) or
`--version X.Y.Z` (override the derived number — only for deliberate moves
like reaching 1.0).

1. `python scripts/release.py plan $ARGUMENTS` — show the user the number and
   what is going into it. If any merged pull request has no impact label, say
   so plainly: it is being counted as a patch and that may be wrong.
2. `scripts/refresh_showcase.sh` — retakes the README and site screenshots
   in every theme, and the social card (needs Docker). If anything under
   `docs/images/` changed, look at every changed picture before going on: a
   picture of a broken screen is worse than an old one. Put them on a branch,
   open a pull request labelled `impact:none`, and have it merged before the
   bump, so the release tag carries the pictures the README shows. The README
   links the files in `docs/images/` directly, so merging is all it takes. The
   Soundsible website takes these pictures from `main` (and its guides from
   the latest release; see `scripts/sync-docs.mjs` in `soundsible.github.io`).
   If `social-card.png` changed, tell the user to upload it under Settings →
   Social preview; GitHub has no API for that.
3. `python scripts/release.py prepare $ARGUMENTS` — opens the bump pull
   request with auto-merge armed.
4. Wait for it to merge. It needs the same required checks as anything else,
   and it touches `shared/**`, so the container builds run: expect this to
   take a while. Poll with `gh pr checks <url> --watch` or come back to it.
5. Merging is the release: `release-tag.yml` tags the merge commit and starts
   the image and release builds on that tag. Check it with
   `gh run list --workflow release-tag.yml --limit 1`. Only if it did not run,
   `python scripts/release.py finish` tags from this checkout instead.
   Wait for the `Release` run on the tag to publish the GitHub Release; if a
   job fails, read its log and re-run the failed jobs
   (`gh run rerun <id> --failed`) rather than the whole run.
6. Rebuild the Soundsible website: `gh workflow run deploy.yml -R
   Arzuparreta/soundsible.github.io`. The release's `refresh_site` job does
   this only when the `SITE_DISPATCH_TOKEN` secret is set, and the site's
   hourly schedule has run hours apart. Check its `docs-release.json` names
   the new tag once the run finishes.
7. Refresh the Soundsible demo GIFs on the user's personal landing,
   `Arzuparreta/Arzuparreta.github.io` (usually checked out beside this
   repository; see also `docs/internal/showcase/README.md`). The landing uses
   `docs/images/demo-light.gif` and `docs/images/demo-dark.gif` from
   `origin/main` copied to `assets/projects/soundsible-light.gif` and
   `assets/projects/soundsible-dark.gif`, with the `?ref=` of both `<img>` tags
   in `index.html` and the provenance table in `assets/projects/README.md` set
   to the commit that last changed them. If that commit is the one the table
   already names, the landing is up to date. Otherwise verify the page served
   locally, commit, and push to its `main`, which publishes it on GitHub Pages;
   asking for a release authorises that push.

Report the release URL when it exists. Do not hand-edit a version anywhere:
every version in this repository is written by `scripts/version_sync.py`.
