import Foundation

public struct PlaybackDevice: Decodable, Identifiable, Sendable {
    public let id: String
    public let name: String?
    public let type: String?
    public let formFactor: String?
    public let online: Bool?
    public let socketActive: Bool?
    public let protocolVersion: Int?
    public let commands: [String]?

    enum CodingKeys: String, CodingKey {
        case id = "device_id"
        case name = "device_name"
        case type = "device_type"
        case formFactor = "form_factor"
        case online, commands
        case socketActive = "socket_active"
        case protocolVersion = "protocol"
    }

    public var unavailableReason: String? {
        guard online ?? socketActive ?? false else { return "offline" }
        guard protocolVersion != nil else { return "update_required" }
        guard commands?.contains(RemotePlayRequest.name) == true else { return "unsupported" }
        return nil
    }
}

struct PlaybackDeviceList: Decodable {
    let devices: [PlaybackDevice]
}

public struct RemotePlaybackAnswer: Decodable, Sendable {
    public enum Status: String, Decodable, Sendable {
        case applied, rejected, unreachable
    }

    public let status: Status
    public let reason: String?
    public let rev: Int?
}

struct RemotePlayRequest: Encodable {
    static let name = "play.tracks"

    struct Arguments: Encodable {
        let tracks: [RemotePlaybackTrack]
        let index: Int
    }

    let name: String
    let args: Arguments

    init(track: RemotePlaybackTrack) {
        name = Self.name
        args = Arguments(tracks: [track], index: 0)
    }
}

/// A descriptor for the receiving device's resolver, independent of the sender's media access.
public struct RemotePlaybackTrack: Encodable, Sendable {
    enum Source: String, Encodable { case local, preview }

    struct Pending: Encodable {
        let catalogItemId: String
        let artist: String
        let title: String
    }

    let id: String
    let source: Source
    let title: String
    let artist: String
    let album: String
    let duration: Int?
    let youtubeID: String?
    let pendingResolve: Pending?
    let mediaKind: String?
    let enclosure: String?
    let episodeGUID: String?

    enum CodingKeys: String, CodingKey {
        case id, source, title, artist, album, duration, pendingResolve
        case youtubeID = "youtube_id"
        case mediaKind = "media_kind"
        case enclosure = "podcast_enclosure_url"
        case episodeGUID = "podcast_episode_guid"
    }

    public init?(item: PlayableItem, collection: SyncCollection?) {
        guard item.isPlayable, !item.isBrowsable else { return nil }
        let ref = item.streamURL.flatMap { path in
            path.hasPrefix(MediaAccess.prefix) ? String(path.dropFirst(MediaAccess.prefix.count)) : nil
        } ?? item.id
        let song = collection?.remotePlaybackSong(ref: ref, trackID: item.trackID)
        let isPodcast = item.kind == "podcast_episode" || ref.hasPrefix("episode:")
        let isCatalog = ref.hasPrefix("catalog_track:")
        let legacyPreview = item.streamURL?.hasPrefix("/api/preview/stream/") == true
        let legacyFile = item.streamURL?.hasPrefix("/api/static/stream/") == true
        let keys = item.collectionKeys ?? []
        let videoKey = keys.count == 1 && keys[0].hasPrefix("yt:") ? String(keys[0].dropFirst(3)) : nil

        title = item.title
        artist = item.artist
        album = item.album
        duration = item.durationSec.flatMap { $0 >= 0 ? $0 : nil }
        let podcastKeys = isPodcast ? (item.podcastProgressKeys ?? []) : []
        enclosure = podcastKeys.first { $0.count == 2 && $0[0] == "enclosure" }?.last
        let guid = podcastKeys.first { $0.count == 3 && ($0[0] == "feed" || $0[0] == "subscription") }?.last
        mediaKind = isPodcast ? "podcast_episode" : nil

        if isPodcast && (ref.hasPrefix("episode:") || legacyPreview || song?.source == .preview) {
            guard let enclosure, !enclosure.isEmpty else { return nil }
            id = guid ?? enclosure
            episodeGUID = id
            source = .preview
            youtubeID = nil
            pendingResolve = nil
        } else if isCatalog || song?.source == .preview || legacyPreview {
            episodeGUID = nil
            let video = isCatalog ? videoKey : (song?.id ?? item.trackID)
            if let video, YouTubeInput.videoID(video, allowVideoID: true) == video {
                id = video
                youtubeID = video
                pendingResolve = nil
            } else {
                guard !isPodcast, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      !artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                id = isCatalog ? ref : (song?.id ?? item.trackID ?? "")
                youtubeID = nil
                pendingResolve = Pending(catalogItemId: id, artist: artist, title: title)
            }
            source = .preview
        } else {
            // Sync resolves opaque references. Older browse rows carry the exact stream ID.
            guard song != nil || ref.hasPrefix("file:") || legacyFile,
                  let fileID = song?.id ?? item.trackID else { return nil }
            episodeGUID = guid
            id = fileID
            source = .local
            youtubeID = nil
            pendingResolve = nil
        }

        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              id.unicodeScalars.count <= 512,
              [title, artist, album, enclosure ?? ""].allSatisfy({ $0.unicodeScalars.count <= 4096 }) else {
            return nil
        }
    }
}
