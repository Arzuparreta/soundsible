"""The search Page: catalog search (`catalog_search.cached_search`) as titled sections of cards.

The ranking, the top result and the order of the sections are the search
service's; this module only draws them as a Page, with the account's own songs
as collection items (`Collection.annotate_catalog`).
"""

from __future__ import annotations

from shared import pages
from shared.main.catalog import search as catalog_search
from shared.main.pages import cards

MIN_QUERY = 2
_LIMIT = 36

# The search service's section ids, and the Messages that title them.
_TITLES = {
    "top": "search.topResultSection",
    "songs": "search.tabSongs",
    "artists": "search.tabArtists",
    "albums": "search.tabAlbums",
}


def build(params: pages.Params) -> dict:
    query = catalog_search.clean(params.get("q", ""))
    if len(query) < MIN_QUERY:
        return pages.page("search", query, [])
    body, _ = catalog_search.cached_search(query, {"all"}, _LIMIT)
    body = cards.with_account(body)
    rows = {row["id"]: row for row in body.get("items") or []}
    sections = []
    for spec in body.get("sections") or []:
        if spec["id"] not in _TITLES:
            continue
        members = [cards.search_row(rows[item_id]) for item_id in spec.get("item_ids") or [] if item_id in rows]
        members = [card for card in members if card]
        dropped = len(spec.get("item_ids") or []) - len(members)
        sections.append(pages.section(
            spec["id"], spec.get("layout") or "rows", members,
            title=pages.message("main", _TITLES[spec["id"]]),
            total=(spec.get("total") or 0) - dropped,
        ))
    result = pages.page("search", query, sections, partial=bool(body.get("partial_failures")))
    if interpreted := body.get("interpreted_as"):
        result["catalog"] = {"interpreted_as": str(interpreted)}
    return result

