import Foundation
import SoundsibleContract
import SoundsibleCore

/// The station's library imports: the job list and uploading a source file.
@MainActor
@Observable
final class MigrationSettingsModel {
    let runner = SettingsActionRunner()

    private var app: AppModel?

    func bind(_ app: AppModel) {
        self.app = app
    }

    func refresh() async {
        guard let app, let station = app.session.pairedConnection else { return }
        do {
            try await app.stationSettings.refreshMigrationJobs(using: app.client, station: station)
            runner.clear()
        } catch {
            Log.network.error("Migration jobs load failed: \(error.localizedDescription, privacy: .public)")
            runner.setError(error.localizedDescription)
        }
    }

    func upload(fileURL: URL) async {
        guard let app, let station = app.session.pairedConnection else { return }
        await runner.perform(logLabel: "Migration upload") {
            let accessed = fileURL.startAccessingSecurityScopedResource()
            defer {
                if accessed { fileURL.stopAccessingSecurityScopedResource() }
            }
            let data = try Data(contentsOf: fileURL)
            let mime: String = switch fileURL.pathExtension.lowercased() {
            case "json": "application/json"
            case "zip": "application/zip"
            case "csv": "text/csv"
            default: "application/octet-stream"
            }
            _ = try await app.client.uploadMigration(
                filename: fileURL.lastPathComponent,
                mimeType: mime,
                fileData: data,
                using: station
            )
            try await app.stationSettings.refreshMigrationJobs(using: app.client, station: station)
        }
    }
}

/// One import job: its progress, the choice of what to import and the
/// review of tracks that did not match.
@MainActor
@Observable
final class MigrationJobModel {
    private(set) var job: MigrationJob?
    var includeLibrary = true
    var selectedPlaylists: Set<String> = []
    let runner = SettingsActionRunner()

    private let jobID: String
    private var initializedSelection = false
    private var app: AppModel?

    init(jobID: String) {
        self.jobID = jobID
    }

    func bind(_ app: AppModel) {
        self.app = app
    }

    func setPlaylist(_ id: String, selected: Bool) {
        if selected {
            selectedPlaylists.insert(id)
        } else {
            selectedPlaylists.remove(id)
        }
    }

    func load() async {
        guard let app, let station = app.session.pairedConnection else { return }
        do {
            try await app.stationSettings.loadMigrationJob(id: jobID, using: app.client, station: station)
            if let loaded = app.stationSettings.activeMigrationJob {
                job = loaded
                if !initializedSelection {
                    initializedSelection = true
                    selectedPlaylists = Set(loaded.manifest.playlists.map(\.sourceId))
                }
            }
            runner.clear()
        } catch is CancellationError {
            return
        } catch {
            Log.network.error("Migration detail load failed: \(error.localizedDescription, privacy: .public)")
            runner.setError(error.localizedDescription)
        }
    }

    func pollWhileActive() async {
        while !Task.isCancelled {
            await load()
            guard let state = job?.state, state == .queued || state == .running else { return }
            do {
                try await Task.sleep(for: .seconds(2))
            } catch {
                return
            }
        }
    }

    func start(_ current: MigrationJob) async {
        await mutate(logLabel: "Migration start") { [self] app, station in
            let updated = try await app.client.startMigration(
                jobID: current.id,
                includeLibrary: includeLibrary,
                playlistIDs: Array(selectedPlaylists),
                using: station
            )
            await app.collectionStore.refresh()
            return updated
        }
    }

    func control(action: String) async {
        let jobID = jobID
        await mutate(logLabel: "Migration control") { app, station in
            try await app.client.controlMigration(jobID: jobID, action: action, using: station)
        }
    }

    func decide(sourceKey: String, decision: MigrationTrackDecision) async {
        let jobID = jobID
        await mutate(logLabel: "Migration decision") { app, station in
            try await app.client.decideMigrationTrack(
                jobID: jobID,
                sourceKey: sourceKey,
                decision: decision,
                using: station
            )
        }
    }

    private func mutate(
        logLabel: String,
        operation: @MainActor (AppModel, ServerConnection) async throws -> MigrationJob
    ) async {
        guard let app, let station = app.session.pairedConnection else { return }
        await runner.perform(logLabel: logLabel) { [self] in
            job = try await operation(app, station)
        }
    }
}
