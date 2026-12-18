import Foundation
import SoundsibleContract
import SoundsibleCore

/// Pairing with a station, signing in and accepting an invite. A credential
/// that works is handed to the composition root, which adopts it.
@MainActor
@Observable
final class PairingModel {
    private(set) var authBusy = false

    private let session: StationSessionStore
    private let client: SoundsibleClient
    private let offline: OfflineStore
    /// Adopts a working credential and reports whether the station accepted it.
    @ObservationIgnored var adopt: ((ServerConnection) async -> Bool)?

    init(session: StationSessionStore, client: SoundsibleClient, offline: OfflineStore) {
        self.session = session
        self.client = client
        self.offline = offline
    }

    private var coordinator: PairingCoordinator {
        PairingCoordinator(client: client, tokenStore: session.tokenStore)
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
            try self.session.tokenStore.save(connection)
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
            try self.session.tokenStore.save(connection)
            return .paired(connection)
        }
    }

    private func attempt(_ work: () async throws -> PairingOutcome) async -> Bool {
        offline.retireUnclaimedLegacyCopies()
        session.lastError = nil
        do {
            switch try await work() {
            case let .paired(connection):
                UserDefaults.standard.set("retired", forKey: PreferenceKeys.browseCacheOwner)
                return await adopt?(connection) ?? false
            case .awaitingOwnerConfirmation:
                session.lastError = """
                    Your Soundsible accepted the code but is waiting for you to \
                    confirm. Open the pairing sheet on your Soundsible and scan \
                    again — that turns on the confirmation this app needs.
                    """
                return false
            }
        } catch {
            let message = (error as? LocalizedError)?.errorDescription
                ?? error.localizedDescription
            session.lastError = message
            Log.lifecycle.error("Pairing failed: \(message, privacy: .public)")
            return false
        }
    }
}
