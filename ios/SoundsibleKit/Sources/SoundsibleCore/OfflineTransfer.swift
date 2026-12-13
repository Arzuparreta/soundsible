import Foundation

/// A download intent, keyed on disk by the UUID of its current URLSession attempt.
public struct OfflineTransfer: Codable, Equatable, Sendable {
    public let trackID: String
    public let itemID: String?
    public let mediaPath: String?
    public let title: String?
    public let artist: String?
    public var collections: Set<String>
    /// Missing in older journals and while an attempt is active.
    public var failed: Bool?

    public init(
        trackID: String, itemID: String?, mediaPath: String, title: String, artist: String,
        collections: Set<String>
    ) {
        self.trackID = trackID
        self.itemID = itemID
        self.mediaPath = mediaPath
        self.title = title
        self.artist = artist
        self.collections = collections
    }

    /// Reconcile only the attempts observed before URLSession was queried.
    /// Actions during that query can remove an attempt or give its retry a new ID.
    public static func reconcile(
        _ transfers: inout [String: Self], known: Set<String>, attached: Set<String>, library: OfflineLibrary
    ) {
        for id in known.subtracting(attached) {
            guard let transfer = transfers[id], transfer.failed != true else { continue }
            if library.filename(for: transfer.trackID)?.hasPrefix(id + ".") == true {
                // The index write can finish before the journal write.
                transfers.removeValue(forKey: id)
            } else {
                transfers[id]?.failed = true
            }
        }
    }

    public mutating func release(_ collection: String) -> Bool {
        collections.remove(collection)
        return collections.isEmpty
    }

    public static func permitsIndividualRemoval(owners: Set<String>) -> Bool {
        owners.count <= 1
    }
}
