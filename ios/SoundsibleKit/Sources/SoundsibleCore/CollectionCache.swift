import Foundation
import SoundsibleContract

public actor CollectionCache {
    // Older clients could store a current station cursor after dropping fields
    // unknown to their SyncDocument model.
    private static let formatRevision = 1
    private let url: URL
    private let legacyURL: URL?
    private let client: SoundsibleClient
    private var snapshot: SyncDocument?
    private var projection: SyncCollection?
    private var revision = 0
    private var owner: String?

    private struct Stored: Codable {
        var owner: String
        var document: SyncDocument
        var formatRevision: Int?
    }

    public init(directory: URL, legacyDirectory: URL? = nil, client: SoundsibleClient) {
        url = directory.appendingPathComponent("collection.json")
        legacyURL = legacyDirectory.map { $0.appendingPathComponent("collection.json") }
        self.client = client
    }

    public var currentCursor: String? {
        snapshot?.cursor
    }

    public func cached(owner: String) -> SyncCollection? {
        loadFromDisk(owner: owner)
        return projection
    }

    public func refresh(using connection: ServerConnection, owner: String) async throws -> SyncCollection {
        loadFromDisk(owner: owner)
        let revision = self.revision
        while true {
            let requestedCursor = snapshot?.cursor
            let fetched = try await client.syncCollection(cursor: requestedCursor, using: connection)
            let current = await client.connection
            guard !Task.isCancelled, self.revision == revision, self.owner == owner, current == connection
            else { throw CancellationError() }
            // Another refresh may have completed while this request was in flight.
            // Revalidate against its cursor before accepting a different snapshot.
            if let fetched, snapshot?.cursor != requestedCursor, snapshot?.cursor != fetched.cursor {
                continue
            }
            if let fetched, snapshot?.cursor != fetched.cursor {
                snapshot = fetched
                projection = SyncCollection(fetched)
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                let stored = Stored(owner: owner, document: fetched, formatRevision: Self.formatRevision)
                if let data = try? JSONEncoder().encode(stored) {
                    try? data.write(to: url, options: .atomic)
                }
            }
            guard let projection else { throw SoundsibleError.decoding("The station sent no collection.") }
            return projection
        }
    }

    public func remove() {
        revision += 1
        owner = nil
        snapshot = nil
        projection = nil
        try? FileManager.default.removeItem(at: url)
        if let legacyURL {
            try? FileManager.default.removeItem(at: legacyURL)
        }
    }

    private func loadFromDisk(owner: String) {
        guard self.owner != owner else { return }
        self.owner = owner
        revision += 1
        snapshot = nil
        projection = nil
        migrateLegacyIfNeeded()
        guard let data = try? Data(contentsOf: url),
              let stored = try? JSONDecoder().decode(Stored.self, from: data), stored.owner == owner
        else { return }
        if stored.formatRevision == Self.formatRevision {
            snapshot = stored.document
        }
        projection = SyncCollection(stored.document)
    }

    private func migrateLegacyIfNeeded() {
        guard let legacyURL,
              legacyURL != url,
              !FileManager.default.fileExists(atPath: url.path),
              FileManager.default.fileExists(atPath: legacyURL.path) else {
            return
        }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if (try? FileManager.default.moveItem(at: legacyURL, to: url)) == nil,
           let data = try? Data(contentsOf: legacyURL) {
            try? data.write(to: url, options: .atomic)
            try? FileManager.default.removeItem(at: legacyURL)
        }
    }
}
