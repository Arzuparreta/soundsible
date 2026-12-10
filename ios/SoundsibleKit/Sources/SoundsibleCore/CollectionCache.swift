import Foundation
import SoundsibleContract

public actor CollectionCache {
    private let url: URL
    private let client: SoundsibleClient
    private var snapshot: SyncDocument?
    private var projection: SyncCollection?
    private var revision = 0
    private var loaded = false

    public init(directory: URL, client: SoundsibleClient) {
        url = directory.appendingPathComponent("collection.json")
        self.client = client
    }

    public func cached() -> SyncCollection? {
        loadFromDisk()
        return projection
    }

    public func refresh(using connection: ServerConnection) async throws -> SyncCollection {
        loadFromDisk()
        let revision = self.revision
        let requestedCursor = snapshot?.cursor
        let fetched = try await client.syncCollection(cursor: requestedCursor, using: connection)
        let current = await client.connection
        guard !Task.isCancelled, self.revision == revision, current == connection
        else { throw CancellationError() }
        if let fetched, snapshot?.cursor == requestedCursor {
            snapshot = fetched
            projection = SyncCollection(fetched)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(fetched) {
                try? data.write(to: url, options: .atomic)
            }
        }
        guard let projection else { throw SoundsibleError.decoding("The station sent no collection.") }
        return projection
    }

    public func remove() {
        revision += 1
        loaded = true
        snapshot = nil
        projection = nil
        try? FileManager.default.removeItem(at: url)
    }

    private func loadFromDisk() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: url) else { return }
        snapshot = try? JSONDecoder().decode(SyncDocument.self, from: data)
        projection = snapshot.map(SyncCollection.init)
    }
}
