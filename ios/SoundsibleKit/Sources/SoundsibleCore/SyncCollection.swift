import Foundation
import SoundsibleContract

/// One versioned snapshot drives the collection screens and preserves exact
/// playlist membership and ordering when the station is unreachable.
public struct SyncCollection: Sendable {
    private let document: SyncDocument
    private let byRef: [Ref: CollectionSong]
    private let byItem: [String: CollectionSong]
    private let bySource: [String: CollectionSong]

    public init(_ document: SyncDocument) {
        self.document = document
        byRef = Dictionary(document.items.compactMap { song in song.ref.map { ($0, song) } }, uniquingKeysWith: { first, _ in first })
        byItem = Dictionary(document.items.map { ($0.itemId ?? $0.id, $0) }, uniquingKeysWith: { first, _ in first })
        bySource = Dictionary(document.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    public static func legacyPlaylistID(name: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return "playlist:" + (name.addingPercentEncoding(withAllowedCharacters: allowed) ?? name)
    }

    public var playlistPinAliases: [(legacy: String, current: Ref)] {
        document.playlists.map { (Self.legacyPlaylistID(name: $0.name), $0.ref) }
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
            items = document.shows.compactMap { show in
                show.ref.map { folder($0, show.title) }
            }
        case "station-podcasts":
            items = document.shows.map { folder("podcast:\($0.id)", $0.title) }
        case "radio":
            items = document.items.filter { $0.mediaKind != "podcast_episode" && $0.source != .preview }.map(playable)
        case "recently-played":
            let source = resume?.trackID
            let file = document.files.first { $0.id == source }
            var item: CollectionSong?
            if case let .string(id)? = resume?.track?["item_id"] { item = byItem[id] }
            let song = file ?? item ?? source.flatMap { byItem[$0] ?? byRef[$0] ?? bySource[$0] }
            items = song.map { [playable($0, exactFile: file != nil)] } ?? previewResume(resume)
        case let id? where id.hasPrefix("playlist:"):
            let name = String(id.dropFirst("playlist:".count))
            let playlist = document.playlists.first { $0.ref == id }
                ?? document.playlists.first { Self.legacyPlaylistID(name: $0.name) == id || $0.name == name }
            title = playlist?.name
            items = playlist.map { list in
                if let ids = list.itemIds { return ids.compactMap { byItem[$0].map(playable) } }
                return list.items.compactMap { byRef[$0].map(playable) }
            } ?? []
        case let id? where id.hasPrefix("podcast:"):
            let feed = String(id.dropFirst("podcast:".count))
            title = document.shows.first { $0.id == feed }?.title
            items = document.files.filter { $0.mediaKind == "podcast_episode" && $0.podcastFeedId == feed }
                .map { playable($0, exactFile: true) }
        default:
            items = []
        }
        return CarItemsResponse(id: destination, title: title, items: items, status: "ok", playbackState: resume, total: items.count)
    }

    private func folder(_ id: String, _ title: String) -> CarItem {
        CarItem(id: id, kind: "collection", title: title, isBrowsable: true)
    }

    private func previewResume(_ state: RemotePlaybackState?) -> [CarItem] {
        guard let state, let track = state.track,
              case let .string(ref)? = track["media_ref"], ref.hasPrefix("catalog_track:"),
              case let .string(title)? = track["title"] else { return [] }
        var artist = ""
        if case let .string(name)? = track["artist"] { artist = name }
        return [CarItem(id: ref, kind: "playable", trackID: state.trackID, title: title, subtitle: artist, artist: artist,
                        artworkURL: MediaAccess.prefix + ref + "/artwork", streamURL: MediaAccess.prefix + ref,
                        isPlayable: true)]
    }

    private func playable(_ song: CollectionSong) -> CarItem { playable(song, exactFile: false) }

    private func playable(_ song: CollectionSong, exactFile: Bool) -> CarItem {
        let itemID = song.itemId ?? song.id
        let ref = (exactFile ? song.fileRef : nil) ?? song.ref
        return CarItem(
            id: itemID, kind: song.mediaKind ?? "track", trackID: song.id, itemID: itemID,
            title: song.title, subtitle: [song.artist, song.album ?? ""].filter { !$0.isEmpty }.joined(separator: " - "),
            artist: song.artist, album: song.album ?? "",
            durationSec: song.duration.flatMap { Int(exactly: $0.rounded(.towardZero)) },
            artworkURL: ref.map { "\(MediaAccess.prefix)\($0)/artwork" },
            streamURL: ref.map { MediaAccess.prefix + $0 }, isPlayable: song.unavailable != true
        )
    }
}
