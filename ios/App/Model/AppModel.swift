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

    let tokenStore: TokenStore
    let client: SoundsibleClient
    let offline: OfflineStore
    let player: PlayerModel
    let collectionCache: CollectionCache

    func cacheOwner(for connection: ServerConnection) -> String {
        let credential = Data("\(connection.baseURL.absoluteString)\n\(connection.token)".utf8)
        return SHA256.hash(data: credential).map { String(format: "%02x", $0) }.joined()
    }

    var capabilities: Set<Capability> {
        stationSession?.capabilities(implemented: [.search, .podcasts, .downloads, .radio, .remote]) ?? []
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

        await refreshSession()
    }

    func refreshSession() async {
        guard let connection = tokenStore.load() else { return }
        do {
            let session = try await client.stationSession()
            guard !Task.isCancelled, tokenStore.load() == connection else { return }
            if !session.requiresUpdate {
                guard try await client.verifyPairing() else { throw SoundsibleError.unauthorized }
            }
            guard !Task.isCancelled, tokenStore.load() == connection else { return }
            stationSession = session
            stationFailure = nil
            player.setRemoteEnabled(capabilities.contains(.remote))
        } catch SoundsibleError.unauthorized {
            guard !Task.isCancelled, tokenStore.load() == connection else { return }
            await unpair()
            lastError = "This device is no longer paired with your Soundsible."
        } catch {
            guard !Task.isCancelled, tokenStore.load() == connection else { return }
            stationFailure = error.localizedDescription
            Log.lifecycle.error("Station handshake failed: \(error.localizedDescription, privacy: .public)")
        }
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
        player.detach()
        stationSession = nil
        stationFailure = nil
        // The saved tree belongs to that server; another one must not show it.
        if case let .paired(connection) = phase { recentBrowseCache(for: cacheOwner(for: connection)).removeAll() }
        useLegacyBrowseCache = false
        browseCache.removeAll()
        try? tokenStore.clear()
        await collectionCache.remove()
        phase = .unpaired
    }

    private func attempt(_ work: () async throws -> PairingOutcome) async -> Bool {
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
        phase = .paired(connection)
        player.attach(connection: connection, client: client)
    }
}
