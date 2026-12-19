import Foundation
import SoundsibleContract
import SoundsibleCore

/// Downloader preferences and the station's download queue. Each kind of
/// work runs once at a time per account, through a `ScopedTask`.
@MainActor
@Observable
final class DownloadsSettingsModel {
    private(set) var preferences: DownloaderPreferences?
    private(set) var prefsLoadFailed = false
    private(set) var prefsSaveFailed = false
    private(set) var queueLoadError: String?
    var commandError: String?

    private let prefLoads = ScopedTask()
    private let prefSaves = ScopedTask()
    private let queueRefreshes = ScopedTask()
    private let commands = ScopedTask()
    private let isFixture: Bool
    private var app: AppModel?

    /// A model that already holds its preferences (previews and snapshots)
    /// reads nothing from the station.
    init(fixture: DownloaderPreferences? = nil) {
        preferences = fixture
        isFixture = fixture != nil
    }

    func bind(_ app: AppModel) {
        self.app = app
    }

    private var prefScope: AccountScope? { app?.session.downloaderPreferencesScope }

    private var queueScope: AccountScope? {
        app.map { AccountScope(generation: $0.session.pairingGeneration, accountID: $0.session.stationAccount?.id ?? "") }
    }

    var loadingPrefs: Bool { prefLoads.isRunning(in: prefScope) }
    var savingPrefs: Bool { prefSaves.isRunning(in: prefScope) }
    var runningCommand: Bool { commands.isRunning(in: queueScope) }

    /// Preference controls wait while a read or write is in flight or failed.
    var prefsLocked: Bool { loadingPrefs || savingPrefs || prefsLoadFailed || prefsSaveFailed }

    // MARK: - Preferences

    func loadPreferences(owner: AccountScope) async {
        guard let app, !isFixture, app.session.downloaderPreferencesScope == owner, !savingPrefs else { return }
        let store = app.accountSettings
        do {
            let loaded = try await prefLoads.run(in: owner) { try await store.readDownloaderPreferences(scope: owner) }
            guard app.session.downloaderPreferencesScope == owner else { return }
            preferences = loaded
            prefsLoadFailed = false
            prefsSaveFailed = false
        } catch is CancellationError {
            return
        } catch {
            guard app.session.downloaderPreferencesScope == owner else { return }
            Log.network.error("Downloader preferences load failed: \(error.localizedDescription, privacy: .public)")
            prefsLoadFailed = true
        }
    }

    func updatePreferences(_ update: DownloaderPreferencesUpdate) async {
        guard let app, let owner = prefScope, preferences != nil, !prefsLocked else { return }
        let store = app.accountSettings
        do {
            let confirmed = try await prefSaves.run(in: owner, finishesIfCallerCancels: true) {
                try await store.saveDownloaderPreferences(update, scope: owner)
            }
            guard app.session.downloaderPreferencesScope == owner else { return }
            preferences = confirmed
        } catch is CancellationError {
            return
        } catch {
            guard app.session.downloaderPreferencesScope == owner else { return }
            Log.network.error("Downloader preferences save failed: \(error.localizedDescription, privacy: .public)")
            prefsSaveFailed = true
        }
    }

    // MARK: - Queue

    func refreshQueue() async {
        guard let app, !isFixture, let station = app.session.pairedConnection, let scope = queueScope else { return }
        let settings = app.stationSettings
        let client = app.client
        do {
            try await queueRefreshes.run(in: scope) {
                try await settings.refreshDownloadQueue(using: client, station: station)
            }
            queueLoadError = nil
        } catch is CancellationError {
            return
        } catch {
            Log.network.error("Download queue refresh failed: \(error.localizedDescription, privacy: .public)")
            queueLoadError = error.localizedDescription
        }
    }

    /// Keeps the queue fresh while the screen is active.
    func pollQueue() async {
        while !Task.isCancelled {
            await refreshQueue()
            do {
                try await Task.sleep(for: .seconds(3))
            } catch {
                return
            }
        }
    }

    func sendCommand(_ verb: CommandVerb, _ job: DownloadJob) async {
        guard !runningCommand else { return }
        let ref = job.ref
        await mutateQueue(logLabel: "Download command") { client, station in
            _ = try await client.sendCommand(verb, CommandRequest(ref: ref), using: station)
        }
    }

    func clearFailed() async {
        await mutateQueue(logLabel: "Clear failed downloads") { client, station in
            _ = try await client.clearFailedDownloads(using: station)
        }
    }

    func clearAll() async {
        await mutateQueue(logLabel: "Clear download queue") { client, station in
            try await client.clearAllDownloads(using: station)
        }
    }

    private func mutateQueue(
        logLabel: String,
        operation: @escaping @MainActor @Sendable (SoundsibleClient, ServerConnection) async throws -> Void
    ) async {
        guard let app, let station = app.session.pairedConnection, let scope = queueScope else { return }
        let client = app.client
        do {
            try await commands.run(in: scope) { try await operation(client, station) }
            await refreshQueue()
        } catch is CancellationError {
            return
        } catch {
            Log.network.error("\(logLabel, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            commandError = error.localizedDescription
        }
    }
}
