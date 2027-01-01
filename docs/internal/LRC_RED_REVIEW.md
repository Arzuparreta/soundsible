# lrc.red terms limits: review later

Status: open. The owner asked on 1 Jan 2027 to leave this note and review it
another day. This file does not change the shipped resolver.

## What landed without a prior owner decision

On 15 Nov 2026 the owner asked to implement lrc.red as a complement to LRCLIB
and to open a pull request. The implementing session then added limits taken
from lrc.red's published terms, without waiting for that decision:

- a contact address in the lrc.red User-Agent
- a visible credit when the web player shows lrc.red lines
- no lrc.red lyrics on Subsonic or OpenSubsonic, because those formats have
  nowhere to show the credit
- a test that fails if the contact constant has no `@`

The first session stopped before commit and asked the owner to insert the
email. A later session finished [PR #452](https://github.com/Arzuparreta/soundsible/pull/452)
and kept the same limits. `AGENTS.md` does not ask agents to enforce those
terms.

## Where it still lives

- `shared/main/lyrics.py`: `_LRC_RED_CONTACT`, `_LRC_RED_USER_AGENT`, and the
  comment that cites lrc.red's terms
- `shared/main/routes/library.py`: provider credit beside the lines
- `shared/main/routes/subsonic.py`: lrc.red lyrics withheld from Subsonic
  clients
- `tests/test_lyrics.py`: `test_lrc_red_requests_carry_its_own_client_identification`

## Review

Decide whether those limits stay, change, or go. Until then, leave the
resolver as it is.
