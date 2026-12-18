import Foundation
import SoundsibleContract
import SoundsibleCore

/// The composition root: builds the stores and services once, hands them to
/// the features, and runs the pairing lifecycle that touches all of them —
/// adopting a station, the handshake, token rotation, unpairing and the
/// station's live events.
@MainActor
@Observable
final class AppModel {
    let client: SoundsibleClient
    let session: StationSessionStore
    let collectionStore: CollectionStore
    let accountSettings: AccountSettingsStore
    let stationSettings: StationSettingsStore
    let playOnDevice: PlayOnDeviceService
    let deepLinks: DeepLinkInbox
    let pairing: PairingModel
    let player: PlaybackController
    let offline: OfflineStore
    let preferences: PreferencesStore
    let haptics: HapticsService

    private let spotlightIndexer: SpotlightIndexer
    private(set) var artworkService: ArtworkService?
    @ObservationIgnored private var stationSocket: StationSocket?

    init(tokenStore: TokenStore = KeychainTokenStore.shared) {
        let client = SoundsibleClient(
            transport: LoggingTransport(base: URLSessionTransport()),
            tokenStore: tokenStore
        )
        let session = StationSessionStore(tokenStore: tokenStore)
        let offline = OfflineStore.shared
        let preferences = PreferencesStore()
        let spotlight = SpotlightIndexer()
        self.spotlightIndexer = spotlight
        self.client = client
        self.session = session
        self.offline = offline
        self.preferences = preferences
        self.collectionStore = CollectionStore(session: session, client: client, spotlight: spotlight)
        self.accountSettings = AccountSettingsStore(session: session, client: client)
        self.stationSettings = StationSettingsStore()
        self.playOnDevice = PlayOnDeviceService(session: session, client: client)
        self.deepLinks = DeepLinkInbox()
        self.pairing = PairingModel(session: session, client: client, offline: offline)
        self.haptics = HapticsService(preferences: preferences)
        self.player = PlaybackController(offline: offline, preferences: preferences)

        let collectionStore = self.collectionStore
        player.configureCollectionProvider { collectionStore.collection }
        pairing.adopt = { [weak self] connection in
            guard let self else { return false }
            self.adopt(connection)
            await self.refreshSession()
            return self.session.phase == .paired(connection)
        }
        accountSettings.onCurrentDeviceRevoked = { [weak self] in
            await self?.unpair()
        }
    }

    // MARK: - Lifecycle

    func start() async {
        guard let connection = session.tokenStore.load() else {
            session.markUnpaired()
            return
        }
        adopt(connection)
        await collectionStore.loadCached(using: connection, generation: session.pairingGeneration)
        await refreshSession()
    }

    /// The station handshake: what it allows decides what every feature offers.
    func refreshSession() async {
        guard case let .paired(connection) = session.phase else { return }
        let generation = session.pairingGeneration
        do {
            let handshake = try await client.stationSession()
            guard session.isCurrent(connection, generation: generation) else { return }
            if !handshake.requiresUpdate {
                do {
                    guard try await client.verifyPairing() else { throw SoundsibleError.unauthorized }
                } catch SoundsibleError.forbidden {
                    // A signed-in session is not a paired device, so there is
                    // nothing to verify; the handshake above already proved the token.
                }
            }
            guard session.isCurrent(connection, generation: generation) else { return }
            session.adopt(handshake)
            let capabilities = session.capabilities
            SearchHistoryStorage.setSupportsSearch(capabilities.contains(.search), owner: session.cacheOwner(for: connection))
            if case let .compatible(response) = handshake {
                player.podcast.setAccount(response.account?.id ?? (response.requiresLogin ? nil : "anonymous"))
                player.listening.configure(account: capabilities.contains(.listeningEvents) ? response.account?.id : nil)
            } else {
                player.listening.configure(account: nil)
            }
            let remoteSupported = capabilities.contains(.remote)
            player.remote.setEnabled(remoteSupported)
            stationSocket?.register(includeRemoteCommands: remoteSupported)
            player.autoplay.configure(
                supported: capabilities.contains(.autoplay),
                canEditDefault: capabilities.contains(.autoplaySettings)
            )
            if !handshake.requiresUpdate {
                await collectionStore.refresh()
                guard session.isCurrent(connection, generation: generation) else { return }
                if capabilities.contains(.playbackSettings) || capabilities.contains(.dj) {
                    await stationSettings.refreshPlaybackSettings(using: client, station: connection)
                    guard session.isCurrent(connection, generation: generation) else { return }
                    if let settings = stationSettings.playbackSettings {
                        player.loudness.setEnabled(settings.volumeLeveling)
                        player.dj.syncServerMixing(settings.djMixing)
                    }
                }
                if remoteSupported {
                    Task { await player.remote.refreshDevices() }
                }
            }
        } catch SoundsibleError.unauthorized {
            guard session.isCurrent(connection, generation: generation) else { return }
            await unpair()
            session.lastError = "This device is no longer paired with your Soundsible."
        } catch {
            guard session.isCurrent(connection, generation: generation) else { return }
            session.fail(error.localizedDescription)
            Log.lifecycle.error("Station handshake failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Account Switching

    func changePassword(currentPassword: String?, newPassword: String) async throws {
        guard case let .paired(station) = session.phase else { throw SoundsibleError.notConfigured }
        let generation = session.pairingGeneration
        let auth = try await client.changePassword(
            currentPassword: currentPassword,
            newPassword: newPassword,
            deviceName: DeviceIdentity.name,
            using: station
        )
        guard session.isCurrent(station, generation: generation) else { throw CancellationError() }
        let updated = ServerConnection(baseURL: station.baseURL, token: auth.token)
        try session.tokenStore.save(updated)

        offline.migrateOwner(from: station, to: updated)
        stationSocket?.disconnect()
        let nextArtwork = ArtworkService(connection: updated)
        let nextSocket = makeSocket(for: updated)
        self.artworkService = nextArtwork
        self.stationSocket = nextSocket
        session.rotate(to: updated)
        player.rotateConnection(updated, artworkService: nextArtwork, socket: nextSocket)
        await refreshSession()
    }

    func logout() async {
        if case let .paired(connection) = session.phase {
            try? await client.logout(using: connection)
        }
        await unpair()
    }

    func unpair() async {
        stationSocket?.disconnect()
        stationSocket = nil
        artworkService?.invalidateAll()
        artworkService = nil
        stationSettings.reset()
        spotlightIndexer.clearAll()
        deepLinks.pendingDeepLink = nil

        offline.discardPendingDownloads()
        offline.useConnection(nil)
        player.detach()
        if case let .paired(connection) = session.phase {
            SearchHistoryStorage.remove(owner: session.cacheOwner(for: connection))
        }
        collectionStore.reset()
        session.endPairing()
        try? session.tokenStore.clear()
        await collectionStore.removeCache()
    }

    func playSharedTrack(_ capsule: TrackShareCapsule) async throws {
        if let tracks = collectionStore.collection?.items(in: .allTracks).items,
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

    // MARK: - Adopting a Station

    private func adopt(_ connection: ServerConnection) {
        stationSocket?.disconnect()
        stationSocket = nil
        artworkService?.invalidateAll()

        offline.useConnection(connection)
        offline.restoreDownloads()
        collectionStore.reset()
        session.beginPairing(connection)

        let nextArtwork = ArtworkService(connection: connection)
        self.artworkService = nextArtwork
        let nextSocket = makeSocket(for: connection)
        self.stationSocket = nextSocket
        player.attach(connection: connection, client: client, artworkService: nextArtwork, socket: nextSocket)
    }

    private func makeSocket(for connection: ServerConnection) -> StationSocket {
        StationSocket(
            connection: connection,
            instanceID: player.presence.instanceID,
            onEvent: { [weak self] event in
                self?.handleSocketEvent(event)
            },
            onCommand: { [weak self] command, instanceID in
                guard let self else { return .rejected(reason: "invalid_state") }
                return await self.player.presence.execute(command, instanceID: instanceID)
            }
        )
    }

    private func handleSocketEvent(_ event: StationEvent) {
        switch event {
        case .connected:
            stationSocket?.register(includeRemoteCommands: session.capabilities.contains(.remote))
            player.presence.publishState()
            Task { await player.remote.handleSocketConnected() }

        case let .libraryUpdated(changed):
            if changed.coverChanged == true {
                artworkService?.invalidateAll()
            }
            Task { await collectionStore.refreshIfChanged(cursor: changed.cursor) }

        case let .favouritesUpdated(changed), let .savedEntitiesUpdated(changed):
            Task { await collectionStore.refreshIfChanged(cursor: changed.cursor) }

        case .loudnessUpdated:
            Task {
                await collectionStore.refresh()
                if case let .paired(station) = session.phase,
                   session.isAdmin || session.capabilities.contains(.libraryMaintenance) {
                    await stationSettings.refreshLoudnessStatus(using: client, station: station)
                }
            }

        case let .downloaderUpdate(update):
            stationSettings.applyDownloaderUpdate(update)

        case let .downloaderLog(entry):
            stationSettings.appendDownloaderLog(entry)

        case .discoveryFeedReady:
            accountSettings.noteDiscoveryFeedReady()

        case let .deviceUpdated(updated):
            player.remote.handleDeviceUpdated(updated)

        case let .deviceState(state):
            player.remote.handleDeviceState(state)
        }
    }
}
