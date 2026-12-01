# View layout rework (2026-12)

Decision record for the second pass over the entity pages (artist, album,
playlist, podcast), the search results and the browse shelves. It supersedes
the detail composition in [VIEW_REDESIGN.md](VIEW_REDESIGN.md#final-detail-composition-after-user-feedback):
the labelled native selector between the artwork and the songs is gone. The
component contract is in [DESIGN_SYSTEM.md](../ui/DESIGN_SYSTEM.md).

## What the owner rejected

On a wide pane the artist header had no reading order. The content selector
("Full discography ▾") sat under the name and looked like a subtitle, Play
and Start radio were pushed to the far edge, the bookmark floated alone in the
top corner, and a full-width filter field and a half-width "Latest release"
card each took a row before the first song. At 1920×1080 the first top track
started around 590 px down. Search had its filters on a row of their own, a
"Top result" card with empty space under it, provider labels ("Deezer",
"Youtube") on every song, song rows inset from their heading, and every album
and artist laid out as a full grid in "All".

## Decisions

| Area | Decision | Why |
| --- | --- | --- |
| Entity header | Kind, name, credit, facts, then one command row, beside the artwork on a wide pane and under it on a narrow one. | One reading order: what it is, who made it, what you can do with it. The row ends on the artwork's lower edge, so the header is as tall as the artwork and no taller. |
| Commands | Play first, then the secondary command (Start radio), bookmark, options. The bookmark left the corner. | Everything you can do with the page's subject is in one place. |
| Library or catalogue | One filter chip, "My library · N", closing the command row; pressed, the page lists the songs you own, with a check and the bookmark's tint. It wraps under the commands when the row is full. | The same model as a show's "Downloaded only" chip. A select hid the other choice and read as a heading; two chips cost a whole row on every layout. |
| Filter field | On desktop it shares the row of Back, at the far end, as the touch top bar has its search. On an artist's catalogue view it says what it filters: "Filter top tracks". | It no longer costs a full-width row above the music. |
| Artist content | Top tracks show five, "See all" opens ten; on a pane at least 46rem wide the latest release stands in its own column beside them. Rows name the album, not the artist the page is about. | The first songs move up by a whole section; the second line says something the header does not. |
| Album content | No sleeve on every row, and no artist unless a song credits someone other than the album's artist. On phones the second line is the track number and duration. | Twelve copies of the cover and of the artist's name were the noisiest part of the page. |
| Search toolbar | Result-kind chips stand right after the field, which keeps a readable width; on a narrow pane they wrap under it as a whole. | The filters read as part of the search without a second layout for desktop and mobile. |
| Search "All" | Artists and albums are rails whose "See all" switches to that kind; the filtered kind shows the browse grid. The top result stands as tall as the songs beside it, artwork above its name. No provider labels. | "All" is an overview; a grid belongs to the view that asked for one kind. |
| Shelves and cards | `Section` and `MediaCardContent` replace five heading recipes and five card recipes (artist page, search, Discover, Home new releases, bookmarks). | One type size, one rhythm, one place for "See all". |
| Library rows on entity pages | Visible options button on desktop, as catalogue rows already had. | Both row recipes expose their menu (U3). |

## Independent reviews

Two fresh reviewers, one on the rendered UI and one on the module structure,
saw the change before it was committed. Confirmed and fixed:

- `EntityHero` and `Section` read their slot props twice, which built a
  second, hidden copy of each: an artist's options control polled the
  download status twice. Slots are drawn through the `Show` callback now, with
  unit tests counting the instances.
- A section command beside a short heading broke the heading mid-word at
  360 px, Spanish, Large ("Cancione/s"); the command now moves under it.
- Play lost its label at 375 px; the label thresholds are in ems of the label
  size, so they follow the interface size.
- The pressed library chip was louder than Play and unlike the pressed
  bookmark beside it; both share one tint, and the chip shows a check.
- On phones an entity's name was the size of the section headings under it;
  artist and album names use the page-title size.
- The top result named its kind in a pill that vanished in the light theme;
  it uses the entity header's kind line.
- The fold toggle and placeholder sections were written several times
  (`ExpandAction`, `SkeletonSection`); the search placeholders moved out of
  `design/` next to the route whose classes they use; the remaining raw focus
  rings across the UI use `--focus-ring`; dead code went (an unused
  stylesheet, a rule no element matched, an unused prop and alias token).

Noted and not changed here: song rows from the catalogue and from the library
still lay out their trailing controls differently (two row recipes predating
this change), and the page name pill at the foot of the desktop view can
cover the last cards of a shelf.

## Measured

Top edge of the first song, showcase catalogue, an owned artist with a latest
release and an owned album, Normal size, `origin/main` against this change:

| Page | 1600×900 desktop | 390×844 phone |
| --- | ---: | ---: |
| Artist | 440 → 335 px | 403 → 345 px |
| Album | 284 → 284 px | 247 → 246 px |

The album header gained the kind line and lost the filter row; its rows lost
the sleeve and the repeated artist. At 360 px, Spanish, Large — the browser
suite's worst case — the library chip no longer fits beside the commands and
wraps under them, and the name uses the page-title size: an owned album's
first song starts at 333 px (bound 340; 280 before) and an artist's at 420 px
(bound 425; 320 before, when the top tracks had no visible heading). A
podcast's first episode stays under 360 px.

## Not changed

Row recipes beyond the two options above, virtualization, the page indicator
at the foot of the desktop view, transport, DJ planning and the touch top bar.
