import Foundation
import SoundsibleContract

/// A library or playback row. Its coding keys also read old offline browse caches.
public struct PlayableItem: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let kind: String
    /// Stable account element; trackID and streamURL describe its selected audio.
    public let itemID: String?
    public let trackID: String?
    public let title: String
    public let subtitle: String
    public let artist: String
    public let album: String
    public let albumArtist: String?
    public let durationSec: Int?
    public let artworkURL: String?
    public let streamURL: String?
    public let collectionKeys: [String]?
    public let loudnessLufs: Double?
    public let loudnessPeakDbtp: Double?
    public let trackShareCapsule: TrackShareCapsule?
    public let listeningEvidence: ListeningEvidence?
    public let podcastProgressKeys: [[String]]?
    public let isBrowsable: Bool
    public let isPlayable: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case kind
        case itemID = "item_id"
        case trackID = "track_id"
        case title
        case subtitle
        case artist
        case album
        case albumArtist = "album_artist"
        case durationSec = "duration_sec"
        case artworkURL = "artwork_url"
        case streamURL = "stream_url"
        case collectionKeys = "collection_keys"
        case loudnessLufs = "loudness_lufs"
        case loudnessPeakDbtp = "loudness_peak_dbtp"
        case trackShareCapsule = "track_share_capsule"
        case listeningEvidence = "listening_evidence"
        case podcastProgressKeys = "podcast_progress_keys"
        case isBrowsable = "is_browsable"
        case isPlayable = "is_playable"
    }

    public init(
        id: String,
        kind: String,
        trackID: String? = nil,
        itemID: String? = nil,
        title: String,
        subtitle: String = "",
        artist: String = "",
        album: String = "",
        albumArtist: String? = nil,
        durationSec: Int? = nil,
        artworkURL: String? = nil,
        streamURL: String? = nil,
        collectionKeys: [String]? = nil,
        loudnessLufs: Double? = nil,
        loudnessPeakDbtp: Double? = nil,
        podcastProgressKeys: [[String]]? = nil,
        listeningEvidence: ListeningEvidence? = nil,
        trackShareCapsule: TrackShareCapsule? = nil,
        isBrowsable: Bool = false,
        isPlayable: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.trackID = trackID
        self.itemID = itemID
        self.title = title
        self.subtitle = subtitle
        self.artist = artist
        self.album = album
        self.albumArtist = albumArtist
        self.durationSec = durationSec
        self.artworkURL = artworkURL
        self.streamURL = streamURL
        self.collectionKeys = collectionKeys
        self.loudnessLufs = loudnessLufs
        self.loudnessPeakDbtp = loudnessPeakDbtp
        self.podcastProgressKeys = podcastProgressKeys
        self.listeningEvidence = listeningEvidence
        self.trackShareCapsule = trackShareCapsule
        self.isBrowsable = isBrowsable
        self.isPlayable = isPlayable
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? "track"
        trackID = try container.decodeIfPresent(String.self, forKey: .trackID)
        itemID = try container.decodeIfPresent(String.self, forKey: .itemID)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? "Untitled"
        subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle) ?? ""
        artist = try container.decodeIfPresent(String.self, forKey: .artist) ?? ""
        album = try container.decodeIfPresent(String.self, forKey: .album) ?? ""
        albumArtist = try container.decodeIfPresent(String.self, forKey: .albumArtist)
        durationSec = try container.decodeIfPresent(Int.self, forKey: .durationSec)
        artworkURL = try container.decodeIfPresent(String.self, forKey: .artworkURL)
        streamURL = try container.decodeIfPresent(String.self, forKey: .streamURL)
        collectionKeys = try container.decodeIfPresent([String].self, forKey: .collectionKeys)
        loudnessLufs = try container.decodeIfPresent(Double.self, forKey: .loudnessLufs)
        loudnessPeakDbtp = try container.decodeIfPresent(Double.self, forKey: .loudnessPeakDbtp)
        trackShareCapsule = try container.decodeIfPresent(TrackShareCapsule.self, forKey: .trackShareCapsule)
        listeningEvidence = try container.decodeIfPresent(ListeningEvidence.self, forKey: .listeningEvidence)
        podcastProgressKeys = try container.decodeIfPresent([[String]].self, forKey: .podcastProgressKeys)
        isBrowsable = try container.decodeIfPresent(Bool.self, forKey: .isBrowsable) ?? false
        isPlayable = try container.decodeIfPresent(Bool.self, forKey: .isPlayable) ?? false
    }

    public var loudnessReading: LoudnessReading {
        LoudnessReading(
            loudnessLufs: loudnessLufs,
            loudnessPeakDbtp: loudnessPeakDbtp,
            durationSec: durationSec.map(Double.init)
        )
    }
}

/// The projected collection rows, also used to read the old offline browse cache.
public struct PlayableItemsResponse: Codable, Equatable, Sendable {
    public let id: String?
    public let title: String?
    public let items: [PlayableItem]
    public let status: String?
    public let playbackState: RemotePlaybackState?
    /// Rows in the whole collection; present only on a paged answer.
    public let total: Int?

    enum CodingKeys: String, CodingKey {
        case id, title, items, status, total
        case playbackState = "playback_state"
    }

    init(
        id: String?,
        title: String?,
        items: [PlayableItem],
        status: String?,
        playbackState: RemotePlaybackState?,
        total: Int?
    ) {
        self.id = id
        self.title = title
        self.items = items
        self.status = status
        self.playbackState = playbackState
        self.total = total
    }
}

/// The engine's view of what a device is playing.
///
/// Everything is optional because this doubles as the shape the app *writes*
/// back to `PUT /api/playback/state`, where a partial update is normal.
public struct RemotePlaybackState: Codable, Equatable, Sendable {
    public var trackID: String?
    public var positionSec: Double?
    public var isPlaying: Bool?
    public var deviceID: String?
    public var instanceID: String?
    public var sequence: Int?
    public var track: [String: JSONValue]?
    public var live: [String: JSONValue]?
    public var session: [String: JSONValue]?

    enum CodingKeys: String, CodingKey {
        case trackID = "track_id"
        case positionSec = "position_sec"
        case isPlaying = "is_playing"
        case deviceID = "device_id"
        case instanceID = "instance_id"
        case sequence = "seq"
        case track, live, session
    }

    public init(
        trackID: String? = nil,
        positionSec: Double? = nil,
        isPlaying: Bool? = nil,
        deviceID: String? = nil,
        instanceID: String? = nil,
        sequence: Int? = nil,
        track: [String: JSONValue]? = nil,
        live: [String: JSONValue]? = nil,
        session: [String: JSONValue]? = nil
    ) {
        self.trackID = trackID
        self.positionSec = positionSec
        self.isPlaying = isPlaying
        self.deviceID = deviceID
        self.instanceID = instanceID
        self.sequence = sequence
        self.track = track
        self.live = live
        self.session = session
    }
}

public struct PlaybackStateReceipt: Decodable, Sendable {
    public let status: String?
    public let rev: Int?
}

/// A pairing session as the engine reports it (`shared/api/routes/pairing.py`).
public struct PairingClaim: Codable, Equatable, Sendable {
    public let sessionID: String?
    public let status: String?
    public let token: String?

    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case status
        case token
    }

    public init(sessionID: String?, status: String?, token: String?) {
        self.sessionID = sessionID
        self.status = status
        self.token = token
    }
}

/// What `POST /api/devices/register` needs to know about this phone.
public struct DeviceRegistration: Codable, Equatable, Sendable {
    public let deviceID: String
    public let deviceName: String
    public let deviceType: String

    enum CodingKeys: String, CodingKey {
        case deviceID = "device_id"
        case deviceName = "device_name"
        case deviceType = "device_type"
    }

    public init(deviceID: String, deviceName: String, deviceType: String = "ios") {
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.deviceType = deviceType
    }
}

/// The newest Soundsible release, as `GET /api/updates` reports it
/// (`shared/updates.py`). The app compares it with its own version; the engine
/// asks GitHub so that the phone never has to.
public struct ReleaseInfo: Codable, Equatable, Sendable {
    public let latest: String?
    public let notesURL: String?

    enum CodingKeys: String, CodingKey {
        case latest
        case notesURL = "notes_url"
    }

    public init(latest: String?, notesURL: String?) {
        self.latest = latest
        self.notesURL = notesURL
    }

    /// True when `latest` is a later release than `version`. A prerelease or a
    /// development build is never newer, and never offered an update.
    public func isNewer(than version: String) -> Bool {
        guard let mine = Self.numbers(version), let theirs = latest.flatMap(Self.numbers) else {
            return false
        }
        return mine.lexicographicallyPrecedes(theirs)
    }

    static func numbers(_ value: String) -> [Int]? {
        let text = value.hasPrefix("v") ? value.dropFirst() : Substring(value)
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { part in
            part.allSatisfy(\.isASCII) && part.allSatisfy(\.isNumber) ? Int(part) : nil
        }
        return parts.count == 3 && numbers.count == 3 ? numbers : nil
    }
}
