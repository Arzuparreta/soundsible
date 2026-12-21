import Foundation
import SoundsibleContract
import SoundsibleCore

/// The account's synced collection: the cached copy shown at launch, its
/// refreshes, the commands that change it, and what this account may change.
@MainActor
@Observable
final class CollectionStore {
    private(set) var collection: SyncCollection?
    private(set) var collectionFailure: String?

    private let session: StationSessionStore
    private let cache: CollectionCache
    private let spotlight: SpotlightIndexer
    private let client: SoundsibleClient
    /// Told about every collection this store adopts, cached or refreshed.
    @ObservationIgnored var onCollectionChange: ((SyncCollection) -> Void)?

    init(session: StationSessionStore, client: SoundsibleClient, spotlight: SpotlightIndexer) {
        self.session = session
        self.client = client
        self.spotlight = spotlight
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        self.cache = CollectionCache(
            directory: appSupport.appendingPathComponent("Collection", isDirectory: true),
            legacyDirectory: caches.appendingPathComponent("Collection", isDirectory: true),
            client: client
        )
    }

    // MARK: - Permissions

    var canManageCollection: Bool {
        session.canWriteLibrary && session.stationFailure == nil && collectionFailure == nil
    }

    var canEditPlaylists: Bool {
        canManageCollection && session.capabilities.contains(.playlistEditing)
    }

    var canDuplicatePlaylists: Bool {
        canManageCollection && session.capabilities.contains(.playlistDuplication)
    }

    var canReorderPlaylists: Bool {
        canManageCollection && session.capabilities.contains(.playlistReordering)
    }

    var canEditTrackMetadata: Bool {
        guard case .paired = session.phase else { return false }
        return canManageCollection && session.capabilities.contains(.trackMetadataEditing)
    }

    func collectionActions(
        for ref: Ref, declared: [Action], keys: [String] = [], favouriteCanSave: Bool = false
    ) -> [Action] {
        guard let collection else { return [] }
        let actions = collection.collectionActions(
            for: ref, declared: declared, canWrite: canManageCollection, keys: keys, favouriteCanSave: favouriteCanSave
        )
        return actions.filter { action in
            action != .addToPlaylist || canEditPlaylists || !collection.playlists.isEmpty
        }
    }

    // MARK: - Loading

    /// Forgets the collection of a pairing that ended or changed.
    func reset() {
        collection = nil
        collectionFailure = nil
    }

    func loadCached(using connection: ServerConnection, generation: UUID) async {
        let cached = await cache.cached(owner: session.cacheOwner(for: connection))
        guard session.isCurrent(connection, generation: generation), collection == nil else { return }
        collection = cached
        if let cached {
            spotlight.scheduleIndex(collection: cached)
            onCollectionChange?(cached)
        }
    }

    func refresh() async {
        guard case let .paired(connection) = session.phase else { return }
        let generation = session.pairingGeneration
        guard session.isCurrent(connection, generation: generation) else { return }
        if collection == nil {
            await loadCached(using: connection, generation: generation)
        }
        guard session.isCurrent(connection, generation: generation),
              case .compatible = session.stationSession else { return }
        do {
            let refreshed = try await cache.refresh(using: connection, owner: session.cacheOwner(for: connection))
            guard session.isCurrent(connection, generation: generation) else { return }
            collection = refreshed
            collectionFailure = nil
            spotlight.scheduleIndex(collection: refreshed)
            onCollectionChange?(refreshed)
        } catch {
            guard session.isCurrent(connection, generation: generation) else { return }
            collectionFailure = error.localizedDescription
            Log.network.error("Collection refresh failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Refreshes when a socket event names a cursor other than the cached one.
    func refreshIfChanged(cursor: String?) async {
        let current = await cache.currentCursor
        if cursor == nil || current != cursor {
            await refresh()
        }
    }

    func removeCache() async {
        await cache.remove()
    }

    // MARK: - Commands

    @discardableResult
    func perform(_ verb: CommandVerb, _ request: CommandRequest) async throws -> CommandResult {
        guard case let .paired(connection) = session.phase else { throw SoundsibleError.notConfigured }
        let generation = session.pairingGeneration
        guard session.isCurrent(connection, generation: generation) else { throw CancellationError() }
        guard session.canWriteLibrary else {
            throw SoundsibleError.http(status: 403, message: "This account cannot change the collection.")
        }
        let capabilities = session.capabilities
        switch verb {
        case .createPlaylist, .updatePlaylist, .deletePlaylist:
            guard capabilities.contains(.playlistEditing) else {
                throw SoundsibleError.http(status: 422, message: "This station does not support playlist editing.")
            }
        case .duplicatePlaylist:
            guard capabilities.contains(.playlistDuplication) else {
                throw SoundsibleError.http(status: 422, message: "This station does not support playlist duplication.")
            }
        case .reorderPlaylists:
            guard capabilities.contains(.playlistReordering) else {
                throw SoundsibleError.http(status: 422, message: "This station does not support playlist reordering.")
            }
        default:
            break
        }
        let result: CommandResult
        do {
            result = try await client.sendCommand(verb, request, using: connection)
        } catch {
            guard session.isCurrent(connection, generation: generation) else { throw CancellationError() }
            if case SoundsibleError.http(status: 409, message: _) = error {
                await refresh()
                guard session.isCurrent(connection, generation: generation) else { throw CancellationError() }
            }
            throw error
        }
        guard session.isCurrent(connection, generation: generation) else { throw CancellationError() }
        await refresh()
        guard session.isCurrent(connection, generation: generation) else { throw CancellationError() }
        return result
    }

    // Adds multiple tracks to a playlist with deduplication and a single collection refresh at the end.
    @discardableResult
    func addTracks(_ refs: [Ref], to playlistRef: Ref) async throws -> Int {
        guard case let .paired(connection) = session.phase else { throw SoundsibleError.notConfigured }
        let generation = session.pairingGeneration
        guard session.isCurrent(connection, generation: generation) else { throw CancellationError() }
        guard session.canWriteLibrary else {
            throw SoundsibleError.http(status: 403, message: "This account cannot change the collection.")
        }

        let existing = Set(collection?.playlist(ref: playlistRef)?.items ?? [])
        var seen = existing
        var toAdd: [Ref] = []
        for ref in refs where seen.insert(ref).inserted {
            toAdd.append(ref)
        }
        guard !toAdd.isEmpty else { return 0 }

        var added = 0
        do {
            for ref in toAdd {
                guard session.isCurrent(connection, generation: generation) else { throw CancellationError() }
                let result = try await client.sendCommand(
                    .addToPlaylist,
                    CommandRequest(ref: ref, playlist: playlistRef),
                    using: connection
                )
                guard session.isCurrent(connection, generation: generation) else { throw CancellationError() }
                switch result.status {
                case .done, .unchanged:
                    added += 1
                case .needsReview:
                    throw SoundsibleError.http(status: 409, message: "The station needs you to choose a recording.")
                default:
                    throw SoundsibleError.transport("The station did not confirm the change.")
                }
            }
        } catch {
            if added > 0, session.isCurrent(connection, generation: generation) {
                await refresh()
            }
            throw error
        }
        guard session.isCurrent(connection, generation: generation) else { throw CancellationError() }
        await refresh()
        guard session.isCurrent(connection, generation: generation) else { throw CancellationError() }
        return added
    }

    func writeTrackMetadata(
        ref: Ref, generation: UUID,
        operation: (ServerConnection) async throws -> Void
    ) async throws {
        guard case let .paired(station) = session.phase, session.isCurrent(station, generation: generation),
              canEditTrackMetadata, collection?.editableMusicFile(ref: ref) != nil else {
            throw SoundsibleError.notConfigured
        }
        try await operation(station)
        guard session.isCurrent(station, generation: generation) else { throw CancellationError() }
        await refresh()
        guard session.isCurrent(station, generation: generation) else { throw CancellationError() }
    }
}
