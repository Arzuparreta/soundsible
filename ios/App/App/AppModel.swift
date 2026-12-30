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
    @ObservationIgnored private var preparation: Task<Void, Never>?
    @ObservationIgnored private var backgroundRefresh: Task<Void, Never>?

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
        collectionStore.onCollectionChange = { collection in
            SiriVocabulary.shared.update(from: collection)
        }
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
        await ensurePrepared()
        await refreshSession()
    }

    /// Adopts the stored pairing and the cached collection, once per process.
    ///
    /// Everything that can act without a window waits on this: the phone UI,
    /// and Siri and Shortcuts, which launch the app in the background with no
    /// scene at all. It needs no network, so a request made in a car out of
    /// range of the station still finds the library and its offline copies.
    func ensurePrepared() async {
        if let preparation {
            await preparation.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            guard let connection = self.session.tokenStore.load() else {
                self.session.markUnpaired()
                return
            }
            self.adopt(connection)
            await self.collectionStore.loadCached(using: connection, generation: self.session.pairingGeneration)
        }
        preparation = task
        await task.value
    }

    /// Runs the handshake for a process that has no window to run it.
    ///
    /// Siri can start the app straight into the background, where neither the
    /// launch task nor a scene becoming active asks the station what this
    /// account may do. Actions that depend on it (saving a favourite, DJ)
    /// wait here; a failed handshake is retried by the next caller.
    func ensureSessionRefreshed() async {
        guard session.stationSession == nil else { return }
        if let backgroundRefresh {
            await backgroundRefresh.value
            return
        }
        let task = Task { [weak self] in
            await self?.refreshSession()
            self?.backgroundRefresh = nil
        }
        backgroundRefresh = task
        await task.value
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

    // MARK: - Offline Single-Track Pinning

    /// Ensures a music track is in the station library before pinning it for
    /// offline playback on this device.
    func pinTrackForOffline(_ item: PlayableItem, stationFileID: String? = nil) async throws {
        guard let station = session.pairedConnection, item.isPlayable else { return }
        let generation = session.pairingGeneration
        var synced = collectionStore.collection
        var stationSong = synced?.stationSong(for: item)
        var resolvedFileID = stationFileID ?? stationSong?.id
        let initialTarget = stationSong.flatMap { synced?.playable($0) } ?? item
        let initialPinID = OfflineStore.trackPinID(for: initialTarget, stationFileID: resolvedFileID)
        if let initialPinID {
            guard offline.preparingPinIDs.insert(initialPinID).inserted else { return }
        }
        defer {
            if let initialPinID { offline.preparingPinIDs.remove(initialPinID) }
        }

        var savedItemID: String?
        if stationSong == nil && resolvedFileID == nil && item.kind != "podcast_episode",
           collectionStore.canManageCollection {
            let candidateRef = synced?.itemRef(for: item) ?? MediaAccess.ref(from: item.streamURL)
            if let candidateRef {
                let kind = MediaAccess.refKind(of: candidateRef)
                if kind == .catalogTrack || kind == .item {
                    let result = try await collectionStore.perform(.save, CommandRequest(ref: candidateRef))
                    guard session.isCurrent(station, generation: generation), !Task.isCancelled else { return }
                    if let initialPinID, !offline.preparingPinIDs.contains(initialPinID) {
                        return
                    }
                    if let savedRef = result.item, savedRef.hasPrefix("item:") {
                        savedItemID = String(savedRef.dropFirst("item:".count))
                    }
                    synced = collectionStore.collection
                    stationSong = synced?.stationSong(for: item, savedRef: result.item)
                    resolvedFileID = stationFileID ?? stationSong?.id
                }
            }
        }

        guard !Task.isCancelled else { return }
        if let initialPinID, !offline.preparingPinIDs.contains(initialPinID) {
            return
        }

        let targetItem: PlayableItem
        if let stationSong, let playable = synced?.playable(stationSong) {
            targetItem = playable
        } else if let savedItemID, item.itemID == nil {
            targetItem = PlayableItem(
                id: item.id,
                kind: item.kind,
                trackID: item.trackID,
                itemID: savedItemID,
                title: item.title,
                subtitle: item.subtitle,
                artist: item.artist,
                album: item.album,
                albumArtist: item.albumArtist,
                durationSec: item.durationSec,
                artworkURL: item.artworkURL,
                streamURL: item.streamURL,
                collectionKeys: item.collectionKeys,
                loudnessLufs: item.loudnessLufs,
                loudnessPeakDbtp: item.loudnessPeakDbtp,
                podcastProgressKeys: item.podcastProgressKeys,
                listeningEvidence: item.listeningEvidence,
                trackShareCapsule: item.trackShareCapsule,
                isBrowsable: item.isBrowsable,
                isPlayable: item.isPlayable
            )
        } else {
            targetItem = item
        }
        offline.pinTrack(targetItem, stationFileID: resolvedFileID, connection: station)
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

        case let .discoveryFeedReady(ready):
            accountSettings.noteDiscoveryFeedReady(reason: ready.reason)

        case let .deviceUpdated(updated):
            player.remote.handleDeviceUpdated(updated)

        case let .deviceState(state):
            player.remote.handleDeviceState(state)
        }
    }
}
