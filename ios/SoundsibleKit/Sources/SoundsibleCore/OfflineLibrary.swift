import Foundation

/// One track held on the phone.
public struct OfflineTrack: Codable, Equatable, Sendable {
    public let trackID: String
    public let itemID: String?
    public let filename: String
    public let byteSize: Int64
    public let title: String?
    public let artist: String?
    public var lastPlayedAt: Date?
    public let downloadedAt: Date
    /// Collections that asked for this track. A track survives until the last
    /// one lets go, so removing one playlist never deletes a track another
    /// playlist still wants.
    public var pinnedBy: Set<String>

    public init(
        trackID: String,
        itemID: String? = nil,
        filename: String,
        byteSize: Int64,
        downloadedAt: Date,
        lastPlayedAt: Date? = nil,
        pinnedBy: Set<String> = [],
        title: String? = nil,
        artist: String? = nil
    ) {
        self.trackID = trackID
        self.itemID = itemID
        self.filename = filename
        self.byteSize = byteSize
        self.downloadedAt = downloadedAt
        self.lastPlayedAt = lastPlayedAt
        self.pinnedBy = pinnedBy
        self.title = title
        self.artist = artist
    }
}

/// What is on the phone, what should be, and what has to go.
///
/// Pure bookkeeping — it never touches the filesystem. The app layer performs
/// the downloads and deletions this decides on, which is what makes the policy
/// testable on Linux instead of only on a device with a full disk.
public struct OfflineLibrary: Equatable, Sendable {
    public private(set) var tracks: [String: OfflineTrack]
    /// Ceiling in bytes, or `nil` for "use what you need".
    public var byteBudget: Int64?

    public init(tracks: [OfflineTrack] = [], byteBudget: Int64? = nil) {
        self.tracks = Dictionary(tracks.map { ($0.trackID, $0) }, uniquingKeysWith: { first, _ in first })
        self.byteBudget = byteBudget
    }

    public var usedBytes: Int64 {
        tracks.values.reduce(0) { $0 + $1.byteSize }
    }

    public func isAvailableOffline(_ trackID: String) -> Bool {
        tracks[trackID] != nil
    }

    public func filename(for trackID: String) -> String? {
        tracks[trackID]?.filename
    }

    /// Resolve the persisted item/source association without changing copied bytes.
    public func heldTrackID(for item: PlayableItem) -> String? {
        if let source = item.trackID, !source.isEmpty, tracks[source] != nil { return source }
        if item.kind == "track", !item.id.isEmpty, tracks[item.id] != nil { return item.id }
        if item.streamURL?.hasPrefix(MediaAccess.prefix + "file:") == true { return nil }
        if let itemID = item.itemID, !itemID.isEmpty,
           let match = tracks.values.filter({ $0.itemID == itemID })
               .sorted(by: { $0.downloadedAt < $1.downloadedAt }).first?.trackID {
            return match
        }
        if let ref = MediaAccess.ref(from: item.streamURL), !ref.isEmpty, tracks[ref] != nil {
            return ref
        }
        if item.isPlayable, !item.id.isEmpty, tracks[item.id] != nil {
            return item.id
        }
        return nil
    }

    /// Canonical track identifier used to key offline copies for a playable item.
    public static func resolvedTrackID(for item: PlayableItem, stationFileID: String? = nil) -> String? {
        if let trackID = item.trackID, !trackID.isEmpty { return trackID }
        if let stationFileID, !stationFileID.isEmpty { return stationFileID }
        if let itemID = item.itemID, !itemID.isEmpty { return itemID }
        if let ref = MediaAccess.ref(from: item.streamURL), !ref.isEmpty { return ref }
        if item.isPlayable, !item.id.isEmpty { return item.id }
        return nil
    }

    // MARK: - Pinning

    /// Which of `items` still need fetching for this collection.
    ///
    /// Already-held tracks are pinned in place rather than re-downloaded, so
    /// pinning a playlist that overlaps another costs only the difference.
    public mutating func pin(
        collectionID: String,
        items: [PlayableItem]
    ) -> [PlayableItem] {
        var missing: [PlayableItem] = []
        for item in items where item.isPlayable {
            guard let trackID = Self.resolvedTrackID(for: item) else {
                continue
            }
            let heldID = heldTrackID(for: item) ?? trackID
            if var held = tracks[heldID] {
                held.pinnedBy.insert(collectionID)
                tracks[heldID] = held
            } else {
                missing.append(item)
            }
        }
        return missing
    }

    /// Record a finished download.
    public mutating func store(
        trackID: String,
        itemID: String? = nil,
        filename: String,
        byteSize: Int64,
        collectionID: String,
        now: Date = Date(),
        title: String? = nil,
        artist: String? = nil
    ) {
        if var held = tracks[trackID] {
            held.pinnedBy.insert(collectionID)
            tracks[trackID] = held
            return
        }
        tracks[trackID] = OfflineTrack(
            trackID: trackID,
            itemID: itemID,
            filename: filename,
            byteSize: byteSize,
            downloadedAt: now,
            pinnedBy: [collectionID],
            title: title,
            artist: artist
        )
    }

    /// Move an existing playlist's pin to its stable identifier.
    public mutating func migratePin(from legacy: String, to collection: String) -> Bool {
        guard legacy != collection else { return false }
        var changed = false
        for (trackID, var track) in tracks where track.pinnedBy.contains(legacy) {
            track.pinnedBy.remove(legacy)
            track.pinnedBy.insert(collection)
            tracks[trackID] = track
            changed = true
        }
        return changed
    }

    /// Release a collection and report the tracks nothing wants any more.
    @discardableResult
    public mutating func unpin(collectionID: String) -> [OfflineTrack] {
        var orphaned: [OfflineTrack] = []
        for (trackID, track) in tracks {
            guard track.pinnedBy.contains(collectionID) else { continue }
            var updated = track
            updated.pinnedBy.remove(collectionID)
            if updated.pinnedBy.isEmpty {
                orphaned.append(updated)
                tracks.removeValue(forKey: trackID)
            } else {
                tracks[trackID] = updated
            }
        }
        return orphaned
    }

    public mutating func forget(_ trackID: String) {
        tracks.removeValue(forKey: trackID)
    }

    public mutating func markPlayed(_ trackID: String, at date: Date = Date()) {
        guard var held = tracks[trackID] else { return }
        held.lastPlayedAt = date
        tracks[trackID] = held
    }

    // MARK: - Budget

    /// Evict until the library fits its budget, and report what to delete.
    ///
    /// Least-recently-touched first, and a track that has never been played
    /// counts as last touched when it was downloaded. Tracks pinned by a
    /// collection are never evicted — the person asked for those explicitly, and
    /// silently deleting them is how an offline library stops being trustworthy.
    public mutating func evictToFitBudget(now: Date = Date()) -> [OfflineTrack] {
        guard let byteBudget, usedBytes > byteBudget else { return [] }

        let evictable = tracks.values
            .filter { $0.pinnedBy.isEmpty }
            .sorted { lhs, rhs in
                (lhs.lastPlayedAt ?? lhs.downloadedAt) < (rhs.lastPlayedAt ?? rhs.downloadedAt)
            }

        var evicted: [OfflineTrack] = []
        var used = usedBytes
        for candidate in evictable where used > byteBudget {
            tracks.removeValue(forKey: candidate.trackID)
            used -= candidate.byteSize
            evicted.append(candidate)
        }
        return evicted
    }
}
