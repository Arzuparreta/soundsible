import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI
import UniformTypeIdentifiers

struct MigrationSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(StationSettingsStore.self) private var stationSettings

    @State private var pickingFile = false
    @State private var runner = SettingsActionRunner()

    var body: some View {
        Form {
            Section {
                Button {
                    pickingFile = true
                } label: {
                    Label(StationMessages.native("migration.chooseFile"), systemImage: "square.and.arrow.down")
                }
                .disabled(runner.isWorking || model.session.pairedConnection == nil)

                if runner.isWorking {
                    ProgressView(StationMessages.shell("common.loading"))
                }
            } header: {
                Text(StationMessages.main("migrate.title"))
            } footer: {
                Text(StationMessages.native("migration.emptyNote"))
            }

            SettingsNoticeSection(notice: runner.notice)

            Section {
                if stationSettings.migrationJobs.isEmpty {
                    Text(StationMessages.shell("settings.importNote"))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(stationSettings.migrationJobs, id: \.id) { job in
                        NavigationLink {
                            MigrationJobDetailView(jobID: job.id)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(job.sourceName)
                                        .font(.body.weight(.medium))
                                    Text(job.provider.capitalized)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                migrationStateTag(job.state)
                            }
                        }
                    }
                }
            } header: {
                Text(StationMessages.native("migration.jobs"))
            }
        }
        .navigationTitle(StationMessages.main("migrate.title"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await refresh() }
        .refreshable { await refresh() }
        .fileImporter(
            isPresented: $pickingFile,
            allowedContentTypes: [.json, .zip, .commaSeparatedText, .data],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case let .success(urls):
                if let url = urls.first {
                    Task { await upload(fileURL: url) }
                }
            case let .failure(error):
                Log.network.error("Migration file picker failed: \(error.localizedDescription, privacy: .public)")
                runner.setError(error.localizedDescription)
            }
        }
    }

    private func refresh() async {
        guard let station = model.session.pairedConnection else { return }
        do {
            try await stationSettings.refreshMigrationJobs(using: model.client, station: station)
            runner.clear()
        } catch {
            Log.network.error("Migration jobs load failed: \(error.localizedDescription, privacy: .public)")
            runner.setError(error.localizedDescription)
        }
    }

    private func upload(fileURL: URL) async {
        guard let station = model.session.pairedConnection else { return }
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
            _ = try await model.client.uploadMigration(
                filename: fileURL.lastPathComponent,
                mimeType: mime,
                fileData: data,
                using: station
            )
            try await stationSettings.refreshMigrationJobs(using: model.client, station: station)
        }
    }
}

private struct MigrationJobDetailView: View {
    let jobID: String

    @Environment(AppModel.self) private var model
    @Environment(StationSettingsStore.self) private var stationSettings

    @State private var job: MigrationJob?
    @State private var includeLibrary = true
    @State private var selectedPlaylists: Set<String> = []
    @State private var initializedSelection = false
    @State private var runner = SettingsActionRunner()

    var body: some View {
        Form {
            if let job {
                Section {
                    LabeledContent(StationMessages.main("migrate.title"), value: job.sourceName)
                    LabeledContent(StationMessages.shell("scrobbling.status")) {
                        migrationStateTag(job.state)
                    }
                    LabeledContent(
                        StationMessages.shell("settings.tracks"),
                        value: "\(job.manifest.trackCount)"
                    )
                }

                FormNoticeSection(message: job.error?.isEmpty == false ? job.error : nil)

                if job.state == .analyzed {
                    analyzedSelectionSection(job)
                } else {
                    controlsSection(job)
                }

                let reviewTracks = (job.tracks ?? []).filter { $0.state == .needsReview }
                if !reviewTracks.isEmpty {
                    reviewSection(reviewTracks, jobID: job.id)
                }
            } else {
                Section {
                    ProgressView(StationMessages.shell("common.loading"))
                }
            }

            SettingsNoticeSection(notice: runner.notice)
        }
        .navigationTitle(job?.sourceName ?? StationMessages.main("migrate.title"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await pollWhileActive() }
        .refreshable { await load() }
    }

    @ViewBuilder
    private func analyzedSelectionSection(_ job: MigrationJob) -> some View {
        Section {
            Toggle(StationMessages.native("migration.includeLibrary"), isOn: $includeLibrary)
            ForEach(job.manifest.playlists, id: \.sourceId) { playlist in
                Toggle(isOn: Binding(
                    get: { selectedPlaylists.contains(playlist.sourceId) },
                    set: { enabled in
                        if enabled {
                            selectedPlaylists.insert(playlist.sourceId)
                        } else {
                            selectedPlaylists.remove(playlist.sourceId)
                        }
                    }
                )) {
                    VStack(alignment: .leading) {
                        Text(playlist.name)
                        Text("\(playlist.trackCount)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Button(StationMessages.native("migration.start")) {
                Task { await start(job) }
            }
            .buttonStyle(.borderedProminent)
            .disabled(runner.isWorking)
        } header: {
            Text(StationMessages.native("migration.playlists"))
        }
    }

    @ViewBuilder
    private func controlsSection(_ job: MigrationJob) -> some View {
        Section {
            ForEach(job.counts.keys.sorted(), id: \.self) { key in
                if let count = job.counts[key], count > 0 {
                    LabeledContent(key.replacingOccurrences(of: "_", with: " ").capitalized, value: "\(count)")
                }
            }

            HStack(spacing: 12) {
                if job.state == .running || job.state == .queued {
                    Button(StationMessages.native("migration.pause")) {
                        Task { await control(action: "pause") }
                    }
                } else if job.state == .paused {
                    Button(StationMessages.native("migration.resume")) {
                        Task { await control(action: "resume") }
                    }
                }

                if job.state == .running || job.state == .paused || job.state == .queued {
                    Button(StationMessages.native("migration.cancel"), role: .destructive) {
                        Task { await control(action: "cancel") }
                    }
                }
            }
            .disabled(runner.isWorking)
        }
    }

    private func reviewSection(_ rows: [MigrationTrackRow], jobID: String) -> some View {
        Section {
            ForEach(rows, id: \.sourceKey) { row in
                let sourceTitle = row.source?["title"]?.stringValue ?? row.sourceKey
                let sourceArtist = row.source?["artist"]?.stringValue
                VStack(alignment: .leading, spacing: 6) {
                    Text(sourceTitle).font(.headline)
                    if let sourceArtist, !sourceArtist.isEmpty {
                        Text(sourceArtist)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(Array(row.candidates.prefix(3).enumerated()), id: \.offset) { _, candidate in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(candidate.title).font(.subheadline)
                                if let artist = candidate.artist {
                                    Text(artist).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Button(StationMessages.native("migration.useMatch")) {
                                Task { await decide(sourceKey: row.sourceKey, decision: .useCandidate(candidate)) }
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    Button(StationMessages.native("migration.skipTrack"), role: .destructive) {
                        Task { await decide(sourceKey: row.sourceKey, decision: .skip) }
                    }
                    .font(.subheadline)
                    .buttonStyle(.borderless)
                }
                .padding(.vertical, 4)
            }
        } header: {
            Text(StationMessages.native("migration.reviewTracks"))
        }
    }

    private func load() async {
        guard let station = model.session.pairedConnection else { return }
        do {
            try await stationSettings.loadMigrationJob(id: jobID, using: model.client, station: station)
            if let loaded = stationSettings.activeMigrationJob {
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

    private func pollWhileActive() async {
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

    private func start(_ current: MigrationJob) async {
        await mutateJob(logLabel: "Migration start") { station in
            let updated = try await model.client.startMigration(
                jobID: current.id,
                includeLibrary: includeLibrary,
                playlistIDs: Array(selectedPlaylists),
                using: station
            )
            await model.collectionStore.refresh()
            return updated
        }
    }

    private func control(action: String) async {
        await mutateJob(logLabel: "Migration control") { station in
            try await model.client.controlMigration(jobID: jobID, action: action, using: station)
        }
    }

    private func decide(sourceKey: String, decision: MigrationTrackDecision) async {
        await mutateJob(logLabel: "Migration decision") { station in
            try await model.client.decideMigrationTrack(
                jobID: jobID,
                sourceKey: sourceKey,
                decision: decision,
                using: station
            )
        }
    }

    private func mutateJob(
        logLabel: String,
        operation: @MainActor (ServerConnection) async throws -> MigrationJob
    ) async {
        guard let station = model.session.pairedConnection else { return }
        await runner.perform(logLabel: logLabel) {
            job = try await operation(station)
        }
    }
}

private func migrationStateTag(_ state: MigrationJobState) -> StatusTag {
    let tone: DesignStatusTone = switch state {
    case .completed: .success
    case .running, .queued: .accent
    case .needsReview, .partial, .paused: .warning
    case .failed, .cancelled: .danger
    case .analyzed, .unknown: .neutral
    }
    return StatusTag(state.rawValue.replacingOccurrences(of: "_", with: " "), tone: tone)
}
