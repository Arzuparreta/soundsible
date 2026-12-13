import CryptoKit
import Foundation
import SoundsibleContract
import SoundsibleCore
import SwiftUI

/// Whether we have a Soundsible to talk to, and what it says.
@MainActor
@Observable
final class AppModel {
    enum Phase: Equatable {
        case checking
        case unpaired
        case paired(ServerConnection)
    }

    private(set) var phase: Phase = .checking
    private(set) var stationSession: StationSession?
    private(set) var stationFailure: String?
    var lastError: String?
    private(set) var collection: SyncCollection?
    private(set) var collectionFailure: String?
    private(set) var pairingGeneration = UUID()
    private(set) var podcastDirectoryRevision = UUID()
    private(set) var podcastCountryRevision = UUID()
    private(set) var discoveryRevision = UUID()
    private var downloaderPreferencesWrite: (owner: String, task: Task<DownloaderPreferences, Error>)?
    private var discoverySettingsWriteOwner: String?
    private var pairedDeviceRevocation: (owner: String, task: Task<Bool, Error>)?
    private var podcastCountryWriteOwner: String?
    private var podcastCountryChange: (owner: String, code: String)?

    var discoverySettingsOwner: String? {
        guard case let .compatible(session) = stationSession,
              let account = session.account, capabilities.contains(.discoverySettings) else { return nil }
        return "\(pairingGeneration):\(account.id)"
    }

    var isSavingDiscoverySettings: Bool {
        guard let owner = discoverySettingsOwner else { return false }
        return discoverySettingsWriteOwner == owner
    }

    func updateDiscoveryLearning(_ enabled: Bool?, owner: String, key: UUID) async throws {
        guard discoverySettingsOwner == owner, case let .paired(station) = phase else {
            throw CancellationError()
        }
        guard !isSavingDiscoverySettings else { throw CancellationError() }
        discoverySettingsWriteOwner = owner
        defer {
            if discoverySettingsWriteOwner == owner { discoverySettingsWriteOwner = nil }
        }
        try await client.updateDiscoveryLearning(enabled, idempotencyKey: key, using: station)
        guard discoverySettingsOwner == owner, phase == .paired(station) else { throw CancellationError() }
        discoveryRevision = UUID()
    }

    let tokenStore: TokenStore
    let client: SoundsibleClient
    let offline: OfflineStore
    let player: PlayerModel
    let collectionCache: CollectionCache

    func cacheOwner(for connection: ServerConnection) -> String {
        Self.credentialOwner(for: connection)
    }

    static func credentialOwner(for connection: ServerConnection) -> String {
        let credential = Data("\(connection.baseURL.absoluteString)\n\(connection.token)".utf8)
        return SHA256.hash(data: credential).map { String(format: "%02x", $0) }.joined()
    }

    var searchHistoryOwner: String? {
        guard case let .paired(connection) = phase else { return nil }
        // Pairing credentials belong to one station and account and survive offline launches.
        let owner = cacheOwner(for: connection)
        let available = stationSession == nil
            ? SearchHistoryStorage.supportsSearch(owner: owner)
            : capabilities.contains(.search)
        return available ? owner : nil
    }

    var capabilities: Set<Capability> {
        stationSession?.capabilities(implemented: [
            .search, .podcasts, .downloads, .radio, .remote, .playlistEditing, .playlistDuplication, .playlistReordering,
            .discoveryPages, .podcastDirectory, .lyricsRead, .autoplay, .autoplaySettings, .downloadQueue,
            .discoverySettings, .listeningEvents, .playlistArtwork, .podcastCountrySettings, .trackMetadataEditing,
            .downloaderPreferences, .pairedDeviceManagement, .youtubeSearchPages,
        ]) ?? []
    }

    var pairedDevicesOwner: String? {
        guard case let .compatible(session) = stationSession, let account = session.account,
              account.scopes.contains("library:write"),
              capabilities.contains(.pairedDeviceManagement) else { return nil }
        return "\(pairingGeneration):\(account.id)"
    }

    func readPairedDevices(owner: String) async throws -> [PairedDeviceSummary] {
        if let revocation = pairedDeviceRevocation, revocation.owner == owner {
            _ = await revocation.task.result
        }
        let generation = pairingGeneration
        guard pairedDevicesOwner == owner, case let .paired(station) = phase,
              isCurrentPairing(station, generation: generation) else { throw CancellationError() }
        let devices = try await client.pairedDevices(using: station)
        guard pairedDevicesOwner == owner,
              isCurrentPairing(station, generation: generation) else { throw CancellationError() }
        return devices
    }

    func revokePairedDevice(_ device: PairedDeviceSummary, owner: String) async throws {
        let generation = pairingGeneration
        guard pairedDevicesOwner == owner, case let .paired(station) = phase,
              isCurrentPairing(station, generation: generation),
              pairedDeviceRevocation?.owner != owner else { throw CancellationError() }
        let task = Task { try await client.revokePairedDevice(device.ref, using: station) }
        pairedDeviceRevocation = (owner, task)
        defer { if pairedDeviceRevocation?.owner == owner { pairedDeviceRevocation = nil } }
        let confirmed = try await task.value
        guard pairedDevicesOwner == owner,
              isCurrentPairing(station, generation: generation) else { throw CancellationError() }
        if confirmed && device.isCurrent {
            await unpair()
        }
    }

    var downloaderPreferencesOwner: String? {
        guard case let .compatible(session) = stationSession,
              let account = session.account, capabilities.contains(.downloaderPreferences) else { return nil }
        return "\(pairingGeneration):\(account.id)"
    }

    func readDownloaderPreferences(owner: String) async throws -> DownloaderPreferences {
        if let write = downloaderPreferencesWrite, write.owner == owner {
            // A reopened screen reads after any save from its previous visit.
            _ = await write.task.result
        }
        let generation = pairingGeneration
        guard downloaderPreferencesOwner == owner, case let .paired(station) = phase,
              isCurrentPairing(station, generation: generation) else { throw CancellationError() }
        let preferences = try await client.downloaderPreferences(using: station)
        guard downloaderPreferencesOwner == owner,
              isCurrentPairing(station, generation: generation) else { throw CancellationError() }
        return preferences
    }

    func saveDownloaderPreferences(
        _ update: DownloaderPreferencesUpdate, owner: String
    ) async throws -> DownloaderPreferences {
        let generation = pairingGeneration
        guard downloaderPreferencesOwner == owner, case let .paired(station) = phase,
              isCurrentPairing(station, generation: generation),
              downloaderPreferencesWrite?.owner != owner else { throw CancellationError() }
        let task = Task { try await client.updateDownloaderPreferences(update, using: station) }
        downloaderPreferencesWrite = (owner, task)
        defer { if downloaderPreferencesWrite?.owner == owner { downloaderPreferencesWrite = nil } }
        let preferences = try await task.value
        guard downloaderPreferencesOwner == owner,
              isCurrentPairing(station, generation: generation) else { throw CancellationError() }
        return preferences
    }

    var lyricsAccountID: String? {
        guard case let .compatible(session) = stationSession else { return nil }
        return session.account?.id
    }

    var podcastDirectoryOwner: String? {
        guard case let .compatible(session) = stationSession,
              capabilities.contains(.podcastDirectory) else { return nil }
        return "\(pairingGeneration.uuidString):\(session.account?.id ?? "")"
    }

    var changedPodcastCountry: String? {
        guard let change = podcastCountryChange, change.owner == podcastDirectoryOwner else { return nil }
        return change.code
    }

    var isSavingPodcastCountry: Bool {
        guard let owner = podcastDirectoryOwner else { return false }
        return podcastCountryWriteOwner == owner
    }

    func updatePodcastCountry(_ country: String, owner: String) async throws {
        guard podcastDirectoryOwner == owner, case let .paired(station) = phase else { throw CancellationError() }
        guard canWriteLibrary, !isSavingPodcastCountry else { throw CancellationError() }
        let generation = pairingGeneration
        podcastCountryWriteOwner = owner
        defer { if podcastCountryWriteOwner == owner { podcastCountryWriteOwner = nil } }
        try await client.setPodcastCountry(country, using: station)
        guard isCurrentPairing(station, generation: generation), podcastDirectoryOwner == owner else {
            throw CancellationError()
        }
        podcastCountryChange = (owner, country)
        podcastCountryRevision = UUID()
    }

    func changePodcastSubscription(_ verb: CommandVerb, ref: Ref) async throws -> CommandResult {
        guard case let .paired(connection) = phase else { throw SoundsibleError.notConfigured }
        let generation = pairingGeneration
        let owner = podcastDirectoryOwner
        guard canWriteLibrary, capabilities.contains(.podcasts) else {
            throw SoundsibleError.http(status: 403, message: "This account cannot change podcast subscriptions.")
        }
        let result = try await client.sendCommand(verb, CommandRequest(ref: ref), using: connection)
        guard isCurrentPairing(connection, generation: generation), podcastDirectoryOwner == owner else {
            throw CancellationError()
        }
        if result.status == .done || result.status == .unchanged {
            podcastDirectoryRevision = UUID()
        }
        return result
    }

    var canWriteLibrary: Bool {
        guard case let .compatible(session) = stationSession else { return false }
        return session.account?.scopes.contains("library:write") == true
    }
    /// The last browse tree the engine sent, for when it cannot be reached.
    let browseCache = BrowseCache(
        directory: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Browse", isDirectory: true)
    )
    private(set) var useLegacyBrowseCache = false

    func recentBrowseCache(for owner: String) -> BrowseCache {
        BrowseCache(directory: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Collection/\(owner)", isDirectory: true))
    }

    // Not `lazy`: `@Observable` turns stored properties into computed ones
    // with init accessors, which `lazy` cannot coexist with. Rebuilding a
    // struct that holds two references is free.
    private var coordinator: PairingCoordinator {
        PairingCoordinator(client: client, tokenStore: tokenStore)
    }

    init(tokenStore: TokenStore = KeychainTokenStore()) {
        self.tokenStore = tokenStore
        self.client = SoundsibleClient(
            transport: LoggingTransport(base: URLSessionTransport()),
            tokenStore: tokenStore
        )
        self.collectionCache = CollectionCache(
            directory: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Collection", isDirectory: true),
            client: client
        )
        let offline = OfflineStore.shared
        self.offline = offline
        self.player = PlayerModel(offline: offline)
    }

    /// Decide on launch whether the stored credential still works.
    ///
    /// A revoked device has to say so once, plainly, instead of failing on every
    /// screen it opens.
    func start() async {
        guard let connection = tokenStore.load() else {
            phase = .unpaired
            return
        }
        // Optimistic: a phone in a garage with no signal should still reach its
        // downloaded music instead of being thrown back to the pairing screen.
        useLegacyBrowseCache = UserDefaults.standard.string(forKey: "browse-cache-owner") == nil
            || UserDefaults.standard.string(forKey: "browse-cache-owner") == cacheOwner(for: connection)
        if useLegacyBrowseCache {
            UserDefaults.standard.set(cacheOwner(for: connection), forKey: "browse-cache-owner")
        }
        adopt(connection)
        await loadCachedCollection(using: connection, generation: pairingGeneration)
        await refreshSession()
    }

    func refreshSession() async {
        guard case let .paired(connection) = phase else { return }
        let generation = pairingGeneration
        do {
            let session = try await client.stationSession()
            guard isCurrentPairing(connection, generation: generation) else { return }
            if !session.requiresUpdate {
                guard try await client.verifyPairing() else { throw SoundsibleError.unauthorized }
            }
            guard isCurrentPairing(connection, generation: generation) else { return }
            stationSession = session
            SearchHistoryStorage.setSupportsSearch(capabilities.contains(.search), owner: cacheOwner(for: connection))
            stationFailure = nil
            if case let .compatible(response) = session {
                player.setPodcastProgressAccount(response.account?.id ?? (response.requiresLogin ? nil : "anonymous"))
                player.configureListening(account: capabilities.contains(.listeningEvents) ? response.account?.id : nil)
            } else {
                player.configureListening(account: nil)
            }
            player.setRemoteEnabled(capabilities.contains(.remote))
            player.configureAutoplay(
                supported: capabilities.contains(.autoplay),
                canEditDefault: capabilities.contains(.autoplaySettings)
            )
            if !session.requiresUpdate { await refreshCollection() }
        } catch SoundsibleError.unauthorized {
            guard isCurrentPairing(connection, generation: generation) else { return }
            await unpair()
            lastError = "This device is no longer paired with your Soundsible."
        } catch {
            guard isCurrentPairing(connection, generation: generation) else { return }
            stationFailure = error.localizedDescription
            Log.lifecycle.error("Station handshake failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func refreshCollection() async {
        guard case let .paired(connection) = phase else { return }
        let generation = pairingGeneration
        guard isCurrentPairing(connection, generation: generation) else { return }
        if collection == nil {
            await loadCachedCollection(using: connection, generation: generation)
        }
        guard isCurrentPairing(connection, generation: generation),
              case .compatible = stationSession else { return }
        do {
            let refreshed = try await collectionCache.refresh(using: connection, owner: cacheOwner(for: connection))
            guard isCurrentPairing(connection, generation: generation) else { return }
            collection = refreshed
            collectionFailure = nil
        } catch {
            guard isCurrentPairing(connection, generation: generation) else { return }
            collectionFailure = error.localizedDescription
            Log.network.error("Collection refresh failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    @discardableResult
    func performCollectionCommand(_ verb: CommandVerb, _ request: CommandRequest) async throws -> CommandResult {
        guard case let .paired(connection) = phase else { throw SoundsibleError.notConfigured }
        let generation = pairingGeneration
        guard isCurrentPairing(connection, generation: generation) else { throw CancellationError() }
        guard canWriteLibrary else {
            throw SoundsibleError.http(status: 403, message: "This account cannot change the collection.")
        }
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
            guard isCurrentPairing(connection, generation: generation) else { throw CancellationError() }
            if case SoundsibleError.http(status: 409, message: _) = error {
                await refreshCollection()
                guard isCurrentPairing(connection, generation: generation) else { throw CancellationError() }
            }
            throw error
        }
        guard isCurrentPairing(connection, generation: generation) else { throw CancellationError() }
        await refreshCollection()
        guard isCurrentPairing(connection, generation: generation) else { throw CancellationError() }
        return result
    }

    var canEditTrackMetadata: Bool {
        guard case .paired = phase else { return false }
        return canManageCollection && capabilities.contains(.trackMetadataEditing)
    }

    func writeTrackMetadata(
        ref: Ref, generation: UUID,
        operation: (ServerConnection) async throws -> Void
    ) async throws {
        guard case let .paired(station) = phase, isCurrentPairing(station, generation: generation),
              canEditTrackMetadata, collection?.editableMusicFile(ref: ref) != nil else {
            throw SoundsibleError.notConfigured
        }
        try await operation(station)
        guard isCurrentPairing(station, generation: generation) else { throw CancellationError() }
        await refreshCollection()
        guard isCurrentPairing(station, generation: generation) else { throw CancellationError() }
    }

    private func loadCachedCollection(using connection: ServerConnection, generation: UUID) async {
        let cached = await collectionCache.cached(owner: cacheOwner(for: connection))
        guard isCurrentPairing(connection, generation: generation), collection == nil else { return }
        collection = cached
    }

    private func isCurrentPairing(_ connection: ServerConnection, generation: UUID) -> Bool {
        !Task.isCancelled && pairingGeneration == generation
            && phase == .paired(connection) && tokenStore.load() == connection
    }

    func pair(baseURL: URL, code: String) async -> Bool {
        await attempt {
            try await self.coordinator.pair(
                baseURL: baseURL,
                code: code,
                deviceName: DeviceIdentity.name
            )
        }
    }

    func pairManually(baseURL: URL, token: String) async -> Bool {
        await attempt {
            try await self.coordinator.pairManually(baseURL: baseURL, token: token)
        }
    }

    func unpair() async {
        offline.discardPendingDownloads()
        offline.useConnection(nil)
        player.detach()
        stationSession = nil
        stationFailure = nil
        // The saved tree belongs to that server; another one must not show it.
        if case let .paired(connection) = phase {
            let owner = cacheOwner(for: connection)
            recentBrowseCache(for: owner).removeAll()
            SearchHistoryStorage.remove(owner: owner)
        }
        useLegacyBrowseCache = false
        browseCache.removeAll()
        pairingGeneration = UUID()
        collection = nil
        collectionFailure = nil
        phase = .unpaired
        try? tokenStore.clear()
        await collectionCache.remove()
    }

    private func attempt(_ work: () async throws -> PairingOutcome) async -> Bool {
        offline.retireUnclaimedLegacyCopies()
        lastError = nil
        do {
            switch try await work() {
            case let .paired(connection):
                useLegacyBrowseCache = false
                browseCache.removeAll()
                UserDefaults.standard.set("retired", forKey: "browse-cache-owner")
                adopt(connection)
                await refreshSession()
                return phase == .paired(connection)
            case .awaitingOwnerConfirmation:
                lastError = """
                    Your Soundsible accepted the code but is waiting for you to \
                    confirm. Open the pairing sheet on your Soundsible and scan \
                    again — that turns on the confirmation this app needs.
                    """
                return false
            }
        } catch {
            let message = (error as? LocalizedError)?.errorDescription
                ?? error.localizedDescription
            lastError = message
            Log.lifecycle.error("Pairing failed: \(message, privacy: .public)")
            return false
        }
    }

    private func adopt(_ connection: ServerConnection) {
        offline.useConnection(connection)
        offline.restoreDownloads()
        pairingGeneration = UUID()
        collection = nil
        collectionFailure = nil
        stationSession = nil
        stationFailure = nil
        phase = .paired(connection)
        player.attach(connection: connection, client: client)
    }
}
