import SoundsibleContract
import SoundsibleCore

/// A section of the synced collection: one of the fixed ones below, or one
/// the station names (a playlist ref, a browsable row's id).
struct CollectionSection: Hashable, Sendable, RawRepresentable {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    static let allTracks = CollectionSection(rawValue: "all-tracks")
    static let albums = CollectionSection(rawValue: "albums")
    static let artists = CollectionSection(rawValue: "artists")
    static let playlists = CollectionSection(rawValue: "playlists")
    static let favourites = CollectionSection(rawValue: "favourites")
    static let bookmarks = CollectionSection(rawValue: "bookmarks")
    static let offline = CollectionSection(rawValue: "offline")
    static let radio = CollectionSection(rawValue: "radio")
    static let stationPodcasts = CollectionSection(rawValue: "station-podcasts")
}

extension SyncCollection {
    func items(in section: CollectionSection) -> PlayableItemsResponse {
        items(for: section.rawValue)
    }
}
