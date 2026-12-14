import Foundation
import SoundsibleContract
import SoundsibleCore
import Testing

struct PageShelfPolicyTests {
    private func samplePage() throws -> Page {
        try JSONDecoder().decode(Page.self, from: Data("""
        {
            "kind": "discover",
            "partial": false,
            "generated_at": 1,
            "sections": [
                {
                    "id": "spotlight",
                    "layout": "hero",
                    "cards": [
                        {"ref": "catalog_album:h1", "title": "Hero 1", "actions": []},
                        {"ref": "catalog_album:h2", "title": "Hero 2", "actions": []}
                    ]
                },
                {
                    "id": "release_radar",
                    "layout": "rail",
                    "title": {"catalogue": "main", "key": "searchHome.releaseRadar", "params": {}},
                    "cards": \(cardsJSON(prefix: "catalog_album:r", count: 12))
                },
                {
                    "id": "artists",
                    "layout": "grid_round",
                    "title": {"catalogue": "main", "key": "searchHome.artists", "params": {}},
                    "cards": \(cardsJSON(prefix: "catalog_artist:a", count: 7))
                },
                {
                    "id": "tracks",
                    "layout": "rows",
                    "cards": \(cardsJSON(prefix: "catalog_track:t", count: 8))
                },
                {
                    "id": "empty_shelf",
                    "layout": "rail",
                    "cards": []
                }
            ]
        }
        """.utf8))
    }

    private func cardsJSON(prefix: String, count: Int) -> String {
        let entries = (1...count).map { idx in
            "{\"ref\":\"\(prefix)\(idx)\",\"title\":\"Item \(idx)\",\"actions\":[]}"
        }
        return "[\(entries.joined(separator: ","))]"
    }

    @Test func previewSlicesByLayoutAndLeavesHeroIntact() throws {
        let page = try samplePage()
        let preview = page.preview(railLimit: 10, rowLimit: 5)

        #expect(preview.sections[0].cards.count == 2)
        #expect(preview.sections[1].cards.count == 10)
        #expect(preview.sections[2].cards.count == 7)
        #expect(preview.sections[3].cards.count == 5)
    }

    @Test func expandableSectionIDsReflectFullCount() throws {
        let page = try samplePage()
        #expect(page.expandableSectionIDs(limit: 5) == ["release_radar", "artists", "tracks"])
    }

    @Test func filteringMatchesRequestedSectionOrKeepsAll() throws {
        let page = try samplePage()
        #expect(page.filtering(sectionID: nil).sections.count == page.sections.count)
        #expect(page.filtering(sectionID: "artists").sections.map(\.id) == ["artists"])
    }

    @Test func expandedConvertsRailToGridAndPreservesGridRound() throws {
        let page = try samplePage()

        let expandedRadar = try #require(page.expanded(sectionID: "release_radar"))
        #expect(expandedRadar.sections.count == 1)
        #expect(expandedRadar.sections[0].layout == .grid)
        #expect(expandedRadar.sections[0].title == nil)
        #expect(expandedRadar.sections[0].cards.count == 12)

        let expandedArtists = try #require(page.expanded(sectionID: "artists"))
        #expect(expandedArtists.sections.count == 1)
        #expect(expandedArtists.sections[0].layout == .gridRound)
        #expect(expandedArtists.sections[0].title == nil)
        #expect(expandedArtists.sections[0].cards.count == 7)

        let expandedTracks = try #require(page.expanded(sectionID: "tracks"))
        #expect(expandedTracks.sections[0].layout == .rows)

        #expect(page.expanded(sectionID: "empty_shelf") == nil)
        #expect(page.expanded(sectionID: "missing") == nil)
    }
}
