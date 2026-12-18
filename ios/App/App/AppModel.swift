import CryptoKit
import Foundation
import SoundsibleContract
import SoundsibleCore
import SwiftUI

/// Coordinates station authentication, synced collection state, real-time events,
/// app-wide stores, and player lifecycle.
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
    private(set) var authBusy = false
    var pendingDeepLink: DeepLinkTarget?
    var pendingInvite: InviteLinkParser.Parsed?
    var pendingPairPayload: PairingPayload?

    private var downloaderPreferencesWrite: (owner: String, task: Task<DownloaderPreferences, Error>)?
    private var discoverySettingsWriteOwner: String?
    private var pairedDeviceRevocation: (owner: String, task: Task<Bool, Error>)?
    private var podcastCountryWriteOwner: String?
    private var podcastCountryChange: (owner: String, code: String)?

    let tokenStore: TokenStore
    let client: SoundsibleClient
    let offline: OfflineStore
    let preferences: PreferencesStore
    let stationSettings: StationSettingsStore
    let haptics: HapticsService
    let player: PlayerModel
    let collectionCache: CollectionCache
    let spotlightIndexer = SpotlightIndexer()

    private(set) var artworkService: ArtworkService?
    private(set) var stationSocket: StationSocket?

    private var coordinator: PairingCoordinator {
        PairingCoordinator(client: client, tokenStore: tokenStore)
    }

    init(tokenStore: TokenStore = KeychainTokenStore.shared) {
        self.tokenStore = tokenStore
        self.client = SoundsibleClient(
            transport: LoggingTransport(base: URLSessionTransport()),
            tokenStore: tokenStore
        )
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        self.collectionCache = CollectionCache(
            directory: appSupport.appendingPathComponent("Collection", isDirectory: true),
            legacyDirectory: caches.appendingPathComponent("Collection", isDirectory: true),
            client: client
        )
        let offline = OfflineStore.shared
        let preferences = PreferencesStore()
        self.offline = offline
        self.preferences = preferences
        self.stationSettings = StationSettingsStore()
        self.haptics = HapticsService(preferences: preferences)
        self.player = PlayerModel(offline: offline, preferences: preferences)
        self.player.configureCollectionProvider { [weak self] in self?.collection }
    }

    // MARK: - Ownership & Capabilities

    var pairedConnection: ServerConnection? {
        guard case let .paired(connection) = phase else { return nil }
        return connection
    }

    var availableTabs: [AppTabID] {
        AppTabID.allCases.filter { $0.isAvailable(in: self) }
    }

    func cacheOwner(for connection: ServerConnection) -> String {
        Self.credentialOwner(for: connection)
    }

    static func credentialOwner(for connection: ServerConnection) -> String {
        CredentialHash.owner(for: connection)
    }

    var stationAccount: SessionAccount? {
        guard case let .compatible(session) = stationSession else { return nil }
        return session.account
    }

    var canWriteLibrary: Bool {
        stationAccount?.scopes.contains("library:write") == true
    }

    var isAdmin: Bool {
        capabilities.contains(.accountAdmin)
    }

    var canUseDj: Bool {
        capabilities.contains(.dj)
    }

    var capabilities: Set<Capability> {
        // Live community rooms (WebRTC) and Soundsible Classic are explicitly out of scope.
        stationSession?.capabilities(implemented: [
            .remote,
            .pairedDeviceManagement,
            .downloads,
            .downloadQueue,
            .downloaderPreferences,
            .offline,
            .search,
            .youtubeSearchPages,
            .discover,
            .discoveryPages,
            .discoverySettings,
            .listeningEvents,
            .radio,
            .autoplay,
            .autoplaySettings,
            .dj,
            .podcasts,
            .podcastDirectory,
            .podcastCountrySettings,
            .lyrics,
            .lyricsRead,
            .playlistEditing,
            .playlistDuplication,
            .playlistReordering,
            .playlistArtwork,
            .trackMetadataEditing,
            .scrobbling,
            .accountAdmin,
            .playbackSettings,
            .libraryMaintenance,
            .subsonicAccess,
            .libraryMigration,
        ]) ?? []
    }

    var discoverySettingsOwner: String? {
        guard let account = stationAccount, capabilities.contains(.discoverySettings) else { return nil }
        return "\(pairingGeneration):\(account.id)"
    }

    var isSavingDiscoverySettings: Bool {
        guard let owner = discoverySettingsOwner else { return false }
        return discoverySettingsWriteOwner == owner
    }

    var searchHistoryOwner: String? {
        guard case let .paired(connection) = phase else { return nil }
        let owner = cacheOwner(for: connection)
        let available = stationSession == nil
            ? SearchHistoryStorage.supportsSearch(owner: owner)
            : capabilities.contains(.search)
        return available ? owner : nil
    }

    var pairedDevicesOwner: String? {
        guard let account = stationAccount,
              account.scopes.contains("library:write"),
              capabilities.contains(.pairedDeviceManagement) else { return nil }
        return "\(pairingGeneration):\(account.id)"
    }

    var downloaderPreferencesOwner: String? {
        guard let account = stationAccount, capabilities.contains(.downloaderPreferences) else { return nil }
        return "\(pairingGeneration):\(account.id)"
    }

    var lyricsAccountID: String? {
        stationAccount?.id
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

    var canEditTrackMetadata: Bool {
        guard case .paired = phase else { return false }
        return canManageCollection && capabilities.contains(.trackMetadataEditing)
    }

    // MARK: - Lifecycle

    func start() async {
        guard let connection = tokenStore.load() else {
            phase = .unpaired
            return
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
                do {
                    guard try await client.verifyPairing() else { throw SoundsibleError.unauthorized }
                } catch SoundsibleError.forbidden {
                    // A signed-in session is not a paired device, so there is
                    // nothing to verify; the handshake above already proved the token.
                }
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
            let remoteSupported = capabilities.contains(.remote)
            player.setRemoteEnabled(remoteSupported)
            stationSocket?.register(includeRemoteCommands: remoteSupported)
            player.configureAutoplay(
                supported: capabilities.contains(.autoplay),
                canEditDefault: capabilities.contains(.autoplaySettings)
            )
            if !session.requiresUpdate {
                await refreshCollection()
                guard isCurrentPairing(connection, generation: generation) else { return }
                if capabilities.contains(.playbackSettings) || capabilities.contains(.dj) {
                    await stationSettings.refreshPlaybackSettings(using: client, station: connection)
                    guard isCurrentPairing(connection, generation: generation) else { return }
                    if let settings = stationSettings.playbackSettings {
                        player.setVolumeLevelingEnabled(settings.volumeLeveling)
                        player.syncServerDjMixing(settings.djMixing)
                    }
                }
                if remoteSupported {
                    Task { await player.refreshRemoteDevices() }
                }
            }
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
            spotlightIndexer.scheduleIndex(collection: refreshed)
        } catch {
            guard isCurrentPairing(connection, generation: generation) else { return }
            collectionFailure = error.localizedDescription
            Log.network.error("Collection refresh failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Pairing, Auth & Account Switching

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

    @discardableResult
    func login(baseURL: URL, username: String, password: String) async -> Bool {
        authBusy = true
        defer { authBusy = false }
        return await attempt {
            let auth = try await self.client.login(
                baseURL: baseURL,
                username: username,
                password: password,
                deviceName: DeviceIdentity.name
            )
            let connection = ServerConnection(baseURL: baseURL, token: auth.token)
            try self.tokenStore.save(connection)
            return .paired(connection)
        }
    }

    @discardableResult
    func acceptInvite(baseURL: URL, token: String, username: String, password: String) async -> Bool {
        authBusy = true
        defer { authBusy = false }
        return await attempt {
            let auth = try await self.client.acceptInvite(
                baseURL: baseURL,
                token: token,
                username: username,
                password: password,
                deviceName: DeviceIdentity.name
            )
            let connection = ServerConnection(baseURL: baseURL, token: auth.token)
            try self.tokenStore.save(connection)
            return .paired(connection)
        }
    }

    func changePassword(currentPassword: String?, newPassword: String) async throws {
        guard case let .paired(station) = phase else { throw SoundsibleError.notConfigured }
        let generation = pairingGeneration
        let auth = try await client.changePassword(
            currentPassword: currentPassword,
            newPassword: newPassword,
            deviceName: DeviceIdentity.name,
            using: station
        )
        guard isCurrentPairing(station, generation: generation) else { throw CancellationError() }
        let updated = ServerConnection(baseURL: station.baseURL, token: auth.token)
        try tokenStore.save(updated)

        offline.migrateOwner(from: station, to: updated)
        stationSocket?.disconnect()
        let nextArtwork = ArtworkService(connection: updated)
        let nextSocket = makeSocket(for: updated)
        self.artworkService = nextArtwork
        self.stationSocket = nextSocket
        pairingGeneration = UUID()
        phase = .paired(updated)
        player.rotateConnection(updated, artworkService: nextArtwork, socket: nextSocket)
        await refreshSession()
    }

    func logout() async {
        if case let .paired(connection) = phase {
            try? await client.logout(using: connection)
        }
        await unpair()
    }

    func handleDeepLink(_ target: DeepLinkTarget) {
        switch target {
        case let .invite(baseURL, token):
            pendingInvite = InviteLinkParser.Parsed(baseURL: baseURL, token: token)
        case let .pair(payload):
            pendingPairPayload = payload
        default:
            pendingDeepLink = target
        }
    }

    func playSharedTrack(_ capsule: TrackShareCapsule) async throws {
        if let tracks = collection?.items(for: "all-tracks").items,
           let idx = tracks.firstIndex(where: {
               $0.collectionKeys?.contains("yt:\(capsule.yt)") == true
                   || $0.listeningEvidence?.youtubeID == capsule.yt
           }) {
            try await player.playCollection(tracks, startingAt: idx, title: capsule.title)
            return
        }
        let page = try await client.searchPage(capsule.yt, mode: .youtubeVideo)
        let resolved = page.sections.flatMap(\.cards).compactMap(\.playbackItem)
        guard !resolved.isEmpty else {
            throw SoundsibleError.transport("Could not resolve shared track.")
        }
        try await player.playCollection(resolved, startingAt: 0, title: capsule.title)
    }

    func unpair() async {
        stationSocket?.disconnect()
        stationSocket = nil
        artworkService?.invalidateAll()
        artworkService = nil
        stationSettings.reset()
        spotlightIndexer.clearAll()
        pendingDeepLink = nil

        offline.discardPendingDownloads()
        offline.useConnection(nil)
        player.detach()
        stationSession = nil
        stationFailure = nil
        if case let .paired(connection) = phase {
            SearchHistoryStorage.remove(owner: cacheOwner(for: connection))
        }
        pairingGeneration = UUID()
        collection = nil
        collectionFailure = nil
        phase = .unpaired
        try? tokenStore.clear()
        await collectionCache.remove()
    }

    // MARK: - Collection & Settings Mutations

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

    func readDownloaderPreferences(owner: String) async throws -> DownloaderPreferences {
        if let write = downloaderPreferencesWrite, write.owner == owner {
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

    // MARK: - Private Helpers & Socket Events

    private func loadCachedCollection(using connection: ServerConnection, generation: UUID) async {
        let cached = await collectionCache.cached(owner: cacheOwner(for: connection))
        guard isCurrentPairing(connection, generation: generation), collection == nil else { return }
        collection = cached
        if let cached {
            spotlightIndexer.scheduleIndex(collection: cached)
        }
    }

    private func isCurrentPairing(_ connection: ServerConnection, generation: UUID) -> Bool {
        !Task.isCancelled && pairingGeneration == generation
            && phase == .paired(connection) && tokenStore.load() == connection
    }

    private func attempt(_ work: () async throws -> PairingOutcome) async -> Bool {
        offline.retireUnclaimedLegacyCopies()
        lastError = nil
        do {
            switch try await work() {
            case let .paired(connection):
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
        stationSocket?.disconnect()
        stationSocket = nil
        artworkService?.invalidateAll()

        offline.useConnection(connection)
        offline.restoreDownloads()
        pairingGeneration = UUID()
        collection = nil
        collectionFailure = nil
        stationSession = nil
        stationFailure = nil
        phase = .paired(connection)

        let nextArtwork = ArtworkService(connection: connection)
        self.artworkService = nextArtwork
        let nextSocket = makeSocket(for: connection)
        self.stationSocket = nextSocket
        player.attach(connection: connection, client: client, artworkService: nextArtwork, socket: nextSocket)
    }

    private func makeSocket(for connection: ServerConnection) -> StationSocket {
        StationSocket(
            connection: connection,
            instanceID: player.instanceID,
            onEvent: { [weak self] event in
                self?.handleSocketEvent(event)
            },
            onCommand: { [weak self] command, instanceID in
                guard let self else { return .rejected(reason: "invalid_state") }
                return await self.player.executeRemote(command, instanceID: instanceID)
            }
        )
    }

    private func handleSocketEvent(_ event: StationEvent) {
        switch event {
        case .connected:
            stationSocket?.register(includeRemoteCommands: capabilities.contains(.remote))
            player.publishAfterReconnect()
            Task { await player.handleSocketConnected() }

        case let .libraryUpdated(changed):
            if changed.coverChanged == true {
                artworkService?.invalidateAll()
            }
            Task {
                let current = await collectionCache.currentCursor
                if changed.cursor == nil || current != changed.cursor {
                    await refreshCollection()
                }
            }

        case let .favouritesUpdated(changed), let .savedEntitiesUpdated(changed):
            Task {
                let current = await collectionCache.currentCursor
                if changed.cursor == nil || current != changed.cursor {
                    await refreshCollection()
                }
            }

        case .loudnessUpdated:
            Task {
                await refreshCollection()
                if case let .paired(station) = phase, isAdmin || capabilities.contains(.libraryMaintenance) {
                    await stationSettings.refreshLoudnessStatus(using: client, station: station)
                }
            }

        case let .downloaderUpdate(update):
            stationSettings.applyDownloaderUpdate(update)

        case let .downloaderLog(entry):
            stationSettings.appendDownloaderLog(entry)

        case .discoveryFeedReady:
            discoveryRevision = UUID()

        case let .deviceUpdated(updated):
            player.handleDeviceUpdated(updated)

        case let .deviceState(state):
            player.handleDeviceState(state)
        }
    }
}

extension AppTabID {
    var title: String {
        switch self {
        case .home: StationMessages.shell("nav.home")
        case .discover: StationMessages.native("nav.discover")
        case .library: StationMessages.shell("nav.library")
        case .podcasts: StationMessages.main("nav.podcasts")
        case .dj: StationMessages.native("nav.dj")
        case .downloads: StationMessages.native("nav.downloads")
        case .search: StationMessages.native("nav.search")
        case .settings: StationMessages.shell("nav.settings")
        }
    }

    var systemImage: String {
        switch self {
        case .home: "house"
        case .discover: "sparkles"
        case .library: "music.note.list"
        case .podcasts: "mic"
        case .dj: "wand.and.stars"
        case .downloads: "arrow.down.circle"
        case .search: "magnifyingglass"
        case .settings: "gearshape"
        }
    }

    @MainActor
    func isAvailable(in model: AppModel) -> Bool {
        switch self {
        case .home, .library, .settings: true
        case .discover: model.capabilities.contains(.discoveryPages)
        case .podcasts: model.podcastDirectoryOwner != nil
        case .dj: model.canUseDj
        case .downloads: model.capabilities.contains(.downloadQueue)
        case .search: model.searchHistoryOwner != nil
        }
    }
}
