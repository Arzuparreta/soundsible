import Foundation
import SoundsibleContract
import SoundsibleCore

/// Account settings kept on the station: recommendation learning, the
/// podcast country and subscriptions, downloader preferences and the devices
/// paired with the account. Each write runs in the account scope it began in.
@MainActor
@Observable
final class AccountSettingsStore {
    /// Changes when recommendation settings change.
    private(set) var discoveryRevision = UUID()
    /// Changes when the station pushes a rebuilt Discover feed.
    private(set) var discoveryFeedRevision = UUID()
    /// Changes when the station pushes an updated Home new-releases shelf.
    private(set) var newReleasesRevision = UUID()
    private(set) var podcastDirectoryRevision = UUID()
    private(set) var podcastCountryRevision = UUID()
    private var podcastCountryChange: (scope: AccountScope, code: String)?

    private let discoveryWrites = ScopedTask()
    private let podcastCountryWrites = ScopedTask()
    private let downloaderWrites = ScopedTask()
    private let deviceRevocations = ScopedTask()

    private let session: StationSessionStore
    private let client: SoundsibleClient
    /// Unpairs this device once the station confirms it was revoked.
    @ObservationIgnored var onCurrentDeviceRevoked: (() async -> Void)?

    init(session: StationSessionStore, client: SoundsibleClient) {
        self.session = session
        self.client = client
    }

    /// The live pairing, while `scope` is still the one the station grants.
    private func liveStation(for scope: AccountScope, _ current: (StationSessionStore) -> AccountScope?) throws -> ServerConnection {
        guard current(session) == scope, case let .paired(station) = session.phase,
              session.isCurrent(station, generation: scope.generation) else { throw CancellationError() }
        return station
    }

    // MARK: - Discovery

    var isSavingDiscoverySettings: Bool {
        discoveryWrites.isRunning(in: session.discoverySettingsScope)
    }

    func noteDiscoveryFeedReady(reason: String? = nil) {
        if reason == "new_releases" {
            newReleasesRevision = UUID()
        } else {
            discoveryFeedRevision = UUID()
        }
    }

    func updateDiscoveryLearning(_ enabled: Bool?, scope: AccountScope, key: UUID) async throws {
        guard session.discoverySettingsScope == scope, case let .paired(station) = session.phase else {
            throw CancellationError()
        }
        let client = self.client
        try await discoveryWrites.run(in: scope) {
            try await client.updateDiscoveryLearning(enabled, idempotencyKey: key, using: station)
        }
        guard session.discoverySettingsScope == scope, session.phase == .paired(station) else { throw CancellationError() }
        discoveryRevision = UUID()
        discoveryFeedRevision = UUID()
        newReleasesRevision = UUID()
    }

    // MARK: - Podcasts

    var changedPodcastCountry: String? {
        guard let change = podcastCountryChange, change.scope == session.podcastDirectoryScope else { return nil }
        return change.code
    }

    var isSavingPodcastCountry: Bool {
        podcastCountryWrites.isRunning(in: session.podcastDirectoryScope)
    }

    func updatePodcastCountry(_ country: String, scope: AccountScope) async throws {
        guard session.podcastDirectoryScope == scope, case let .paired(station) = session.phase else {
            throw CancellationError()
        }
        guard session.canWriteLibrary, !isSavingPodcastCountry else { throw CancellationError() }
        let generation = session.pairingGeneration
        let client = self.client
        try await podcastCountryWrites.run(in: scope) {
            try await client.setPodcastCountry(country, using: station)
        }
        guard session.isCurrent(station, generation: generation), session.podcastDirectoryScope == scope else {
            throw CancellationError()
        }
        podcastCountryChange = (scope, country)
        podcastCountryRevision = UUID()
    }

    func changePodcastSubscription(_ verb: CommandVerb, ref: Ref) async throws -> CommandResult {
        guard case let .paired(connection) = session.phase else { throw SoundsibleError.notConfigured }
        let generation = session.pairingGeneration
        let scope = session.podcastDirectoryScope
        guard session.canWriteLibrary, session.capabilities.contains(.podcasts) else {
            throw SoundsibleError.http(status: 403, message: "This account cannot change podcast subscriptions.")
        }
        let result = try await client.sendCommand(verb, CommandRequest(ref: ref), using: connection)
        guard session.isCurrent(connection, generation: generation), session.podcastDirectoryScope == scope else {
            throw CancellationError()
        }
        if result.status == .done || result.status == .unchanged {
            podcastDirectoryRevision = UUID()
        }
        return result
    }

    // MARK: - Downloader Preferences

    func readDownloaderPreferences(scope: AccountScope) async throws -> DownloaderPreferences {
        await downloaderWrites.settle(in: scope)
        let station = try liveStation(for: scope) { $0.downloaderPreferencesScope }
        let preferences = try await client.downloaderPreferences(using: station)
        _ = try liveStation(for: scope) { $0.downloaderPreferencesScope }
        return preferences
    }

    func saveDownloaderPreferences(
        _ update: DownloaderPreferencesUpdate, scope: AccountScope
    ) async throws -> DownloaderPreferences {
        let station = try liveStation(for: scope) { $0.downloaderPreferencesScope }
        let client = self.client
        let preferences = try await downloaderWrites.run(in: scope, finishesIfCallerCancels: true) {
            try await client.updateDownloaderPreferences(update, using: station)
        }
        _ = try liveStation(for: scope) { $0.downloaderPreferencesScope }
        return preferences
    }

    // MARK: - Paired Devices

    func readPairedDevices(scope: AccountScope) async throws -> [PairedDeviceSummary] {
        await deviceRevocations.settle(in: scope)
        let station = try liveStation(for: scope) { $0.pairedDevicesScope }
        let devices = try await client.pairedDevices(using: station)
        _ = try liveStation(for: scope) { $0.pairedDevicesScope }
        return devices
    }

    func revokePairedDevice(_ device: PairedDeviceSummary, scope: AccountScope) async throws {
        let station = try liveStation(for: scope) { $0.pairedDevicesScope }
        let client = self.client
        let ref = device.ref
        let confirmed = try await deviceRevocations.run(in: scope, finishesIfCallerCancels: true) {
            try await client.revokePairedDevice(ref, using: station)
        }
        _ = try liveStation(for: scope) { $0.pairedDevicesScope }
        if confirmed && device.isCurrent {
            await onCurrentDeviceRevoked?()
        }
    }
}
