import SoundsibleContract

public extension Card {
    /// Convert a Page card to the native player's input, preserving collection identity.
    var playbackItem: CarItem? {
        guard let playable else { return nil }
        let parts = playable.ref.split(separator: ":", maxSplits: 1)
        let itemID = parts.count == 2 && parts[0] == "item" ? String(parts[1]) : nil
        let duration = playable.duration.flatMap { Int(exactly: $0.rounded(.towardZero)) }
        return CarItem(
            id: playable.ref,
            kind: "playable",
            itemID: itemID,
            title: title,
            subtitle: subtitle ?? "",
            artist: subtitle ?? "",
            durationSec: duration,
            artworkURL: artwork,
            streamURL: playable.media,
            isPlayable: true
        )
    }
}

public extension Page {
    func appending(_ next: Page) -> Page {
        guard ref == next.ref, kind == next.kind else { return self }
        var merged = self
        merged.cursor = next.cursor == cursor ? nil : next.cursor
        merged.partial = partial || next.partial
        for section in next.sections {
            if let index = merged.sections.firstIndex(where: { $0.id == section.id }) {
                let seen = Set(merged.sections[index].cards.map(\.ref))
                merged.sections[index].cards += section.cards.filter { !seen.contains($0.ref) }
            } else {
                merged.sections.append(section)
            }
        }
        return merged
    }
}
