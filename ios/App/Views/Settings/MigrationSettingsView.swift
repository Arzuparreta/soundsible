import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI
import UniformTypeIdentifiers

struct MigrationSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(StationSettingsStore.self) private var stationSettings

    @State private var pickingFile = false
    @State private var uploading = false
    @State private var errorMessage: String?

    private var connection: ServerConnection? {
        guard case let .paired(station) = model.phase else { return nil }
        return station
    }

    var body: some View {
        Form {
            Section {
                Button {
                    pickingFile = true
                } label: {
                    Label(StationMessages.native("migration.chooseFile"), systemImage: "square.and.arrow.down")
                }
                .disabled(uploading || connection == nil)

                if uploading {
                    ProgressView(StationMessages.shell("common.loading"))
                }
            } header: {
                Text(StationMessages.main("migrate.title"))
            } footer: {
                Text(StationMessages.native("migration.emptyNote"))
            }

            if let errorMessage {
                Section {
                    NoticeBanner(tone: .danger, message: errorMessage)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            }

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
                errorMessage = error.localizedDescription
            }
        }
    }

    private func refresh() async {
        guard let station = connection else { return }
        do {
            try await stationSettings.refreshMigrationJobs(using: model.client, station: station)
            errorMessage = nil
        } catch {
            Log.network.error("Migration jobs load failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = error.localizedDescription
        }
    }

    private func upload(fileURL: URL) async {
        guard let station = connection else { return }
        uploading = true
        defer { uploading = false }
        let accessed = fileURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { fileURL.stopAccessingSecurityScopedResource() }
        }
        do {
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
            errorMessage = nil
            await refresh()
        } catch {
            Log.network.error("Migration upload failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = error.localizedDescription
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
    @State private var busy = false
    @State private var errorMessage: String?

    private var connection: ServerConnection? {
        guard case let .paired(station) = model.phase else { return nil }
        return station
    }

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

                if let error = job.error, !error.isEmpty {
                    Section {
                        NoticeBanner(tone: .danger, message: error)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                }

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

            if let errorMessage {
                Section {
                    NoticeBanner(tone: .danger, message: errorMessage)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            }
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
            .disabled(busy)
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
            .disabled(busy)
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
        guard let station = connection else { return }
        do {
            try await stationSettings.loadMigrationJob(id: jobID, using: model.client, station: station)
            if let loaded = stationSettings.activeMigrationJob {
                job = loaded
                if !initializedSelection {
                    initializedSelection = true
                    selectedPlaylists = Set(loaded.manifest.playlists.map(\.sourceId))
                }
            }
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            Log.network.error("Migration detail load failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = error.localizedDescription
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
        guard let station = connection else { return }
        busy = true
        defer { busy = false }
        do {
            job = try await model.client.startMigration(
                jobID: current.id,
                includeLibrary: includeLibrary,
                playlistIDs: Array(selectedPlaylists),
                using: station
            )
            errorMessage = nil
            await model.refreshCollection()
        } catch {
            Log.network.error("Migration start failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = error.localizedDescription
        }
    }

    private func control(action: String) async {
        guard let station = connection else { return }
        busy = true
        defer { busy = false }
        do {
            job = try await model.client.controlMigration(jobID: jobID, action: action, using: station)
            errorMessage = nil
        } catch {
            Log.network.error("Migration control failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = error.localizedDescription
        }
    }

    private func decide(sourceKey: String, decision: MigrationTrackDecision) async {
        guard let station = connection else { return }
        busy = true
        defer { busy = false }
        do {
            job = try await model.client.decideMigrationTrack(
                jobID: jobID,
                sourceKey: sourceKey,
                decision: decision,
                using: station
            )
            errorMessage = nil
        } catch {
            Log.network.error("Migration decision failed: \(error.localizedDescription, privacy: .public)")
            errorMessage = error.localizedDescription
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
