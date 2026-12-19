/// The search fields available in the existing Sync and cached browse projections.
public enum BrowseCollectionFilter: Equatable {
    case tracks, names, albums, bookmarks, shows, episodes

    public init?(destination: String?) {
        guard let destination else { return nil }
        switch destination {
        case "all-tracks", "favourites": self = .tracks
        case "playlists", "artists": self = .names
        case "albums": self = .albums
        case "bookmarks": self = .bookmarks
        case "podcasts", "station-podcasts": self = .shows
        case _ where ["playlist:", "album:", "artist:"].contains(where: destination.hasPrefix): self = .tracks
        case _ where destination.hasPrefix("podcast:"): self = .episodes
        default: return nil
        }
    }

    public struct Row: Identifiable {
        public struct ID: Hashable {
            let itemID: String
            let occurrence: Int
        }

        public let id: ID
        public let item: PlayableItem
        /// Position in the displayed playback source, including unavailable rows.
        public let playbackIndex: Int
    }

    public static func rows(_ source: [PlayableItem], filter: Self?, text: String) -> [Row] {
        let query = filter == nil ? "" : CollectionSearchPolicy.normalize(text)
        var occurrences: [String: Int] = [:]
        var result: [Row] = []
        for item in source {
            let occurrence = occurrences[item.id, default: 0]
            occurrences[item.id] = occurrence + 1
            if !query.isEmpty, let filter,
               !CollectionSearchPolicy.matches(query, fields: filter.fields(for: item)) { continue }
            result.append(Row(id: Row.ID(itemID: item.id, occurrence: occurrence), item: item, playbackIndex: result.count))
        }
        return result
    }

    private func fields(for item: PlayableItem) -> [String?] {
        switch self {
        case .tracks: [item.title, item.artist, item.album, item.albumArtist]
        case .names, .episodes: [item.title]
        case .albums, .bookmarks: ["\(item.title) \(item.subtitle)"]
        case .shows: [item.title, item.subtitle]
        }
    }
}
