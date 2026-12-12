import SoundsibleContract

public extension MusicSearchCategory {
    func project(_ page: Page) -> Page {
        var result = page
        if self == .all {
            let top = page.sections.first { $0.id == "top" && !$0.cards.isEmpty }.map { section in
                var preview = section
                preview.cards = Array(section.cards.prefix(1))
                return preview
            }
            let songs = page.sections.first { $0.id == Self.songs.sectionID && !$0.cards.isEmpty }.map { section in
                var preview = section
                preview.total = section.total ?? section.cards.count
                preview.cards = Array(section.cards.prefix(Self.songsPreview))
                return preview
            }
            result.sections = [top, songs].compactMap { $0 } + page.sections.filter {
                $0.id != "top" && $0.id != Self.songs.sectionID && !$0.cards.isEmpty
            }
            return result
        }

        // Match the web v1 adapter's insertion order and catalog identity.
        // A top result also appears in its category section on some stations.
        var order: [String] = []
        var cardsByID: [String: Card] = [:]
        for card in page.sections.flatMap(\.cards) {
            let id = card.catalog.flatMap(\.id).flatMap { $0.isEmpty ? nil : $0 } ?? card.ref
            if cardsByID.updateValue(card, forKey: id) == nil { order.append(id) }
        }
        let cards = order.compactMap { cardsByID[$0] }.filter { matches(Self.catalogType(of: $0)) }
        result.sections = cards.isEmpty ? [] : [
            PageSection(id: sectionID, title: Message(catalogue: "main", key: labelKey, params: [:]),
                        layout: layout, cards: cards)
        ]
        return result
    }

    private static func catalogType(of card: Card) -> String {
        if let kind = card.catalog?.kind { return kind.rawValue }
        if card.ref.hasPrefix("catalog_artist:") { return "artist" }
        if card.ref.hasPrefix("catalog_album:") { return "album" }
        if card.ref.hasPrefix("item:") { return "library_track" }
        return "track"
    }
}
