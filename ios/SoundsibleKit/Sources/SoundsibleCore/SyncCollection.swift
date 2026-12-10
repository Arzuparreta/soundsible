import Foundation
import SoundsibleContract

/// One versioned snapshot drives the collection screens and preserves exact
/// playlist membership and ordering when the station is unreachable.
public struct SyncCollection: Sendable {
    private let document: SyncDocument
    private let byRef: [Ref: CollectionSong]
    private let byItem: [String: CollectionSong]

    public init(_ document: SyncDocument) {
        self.document = document
        byRef = Dictionary(document.items.compactMap { song in song.ref.map { ($0, song) } }, uniquingKeysWith: { first, _ in first })
        byItem = Dictionary(document.items.map { ($0.itemId ?? $0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    public func items(for destination: String?, resume: RemotePlaybackState? = nil) -> CarItemsResponse {
        let items: [CarItem]
        var title: String?
        switch destination {
        case nil:
            items = [
                folder("recently-played", "Recently Played"), folder("favourites", "Favourites"),
                folder("playlists", "Playlists"), folder("podcasts", "Podcasts"),
                folder("radio", "Radio Seeds"), folder("all-tracks", "All Tracks"),
            ]
        case "all-tracks":
            items = document.items.filter { $0.inLibrary != false }.map(playable)
        case "favourites":
            items = document.saved.filter(\.favourite).compactMap { byItem[$0.itemId].map(playable) }
        case "playlists":
            items = document.playlists.map { folder($0.ref, $0.name) }
        case "podcasts":
            items = document.shows.map { folder("podcast:\($0.id)", $0.title) }
        case "radio":
            items = document.items.filter { $0.mediaKind != "podcast_episode" && $0.source != .preview }.map(playable)
        case "recently-played":
            let song = resume?.trackID.flatMap { id in
                byItem[id] ?? byRef[id] ?? document.files.first { $0.id == id }
            }
            items = song.map { [playable($0)] } ?? []
        case let id? where id.hasPrefix("playlist:"):
            let name = String(id.dropFirst("playlist:".count))
            let playlist = document.playlists.first { $0.ref == id } ?? document.playlists.first { $0.name == name }
            title = playlist?.name
            items = playlist?.items.compactMap { byRef[$0].map(playable) } ?? []
        case let id? where id.hasPrefix("podcast:"):
            let feed = String(id.dropFirst("podcast:".count))
            title = document.shows.first { $0.id == feed }?.title
            items = document.files.filter { $0.mediaKind == "podcast_episode" && $0.podcastFeedId == feed }.map(playable)
        default:
            items = []
        }
        return CarItemsResponse(id: destination, title: title, items: items, status: "ok", playbackState: resume, total: items.count)
    }

    private func folder(_ id: String, _ title: String) -> CarItem {
        CarItem(id: id, kind: "collection", title: title, isBrowsable: true)
    }

    private func playable(_ song: CollectionSong) -> CarItem {
        let itemID = song.itemId ?? song.id
        let ref = song.ref ?? "item:\(itemID)"
        return CarItem(
            id: itemID, kind: song.mediaKind ?? "track", trackID: song.id, itemID: itemID,
            title: song.title, subtitle: [song.artist, song.album ?? ""].filter { !$0.isEmpty }.joined(separator: " - "),
            artist: song.artist, album: song.album ?? "",
            durationSec: song.duration.flatMap { Int(exactly: $0.rounded(.towardZero)) },
            artworkURL: "\(MediaAccess.prefix)\(ref)/artwork",
            streamURL: MediaAccess.prefix + ref, isPlayable: song.unavailable != true
        )
    }
}
