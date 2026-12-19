import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

/// One import job: progress, what to import, and the tracks to review.
struct MigrationJobDetailView: View {
    let jobID: String

    var body: some View {
        ScreenHost(make: { [jobID] in MigrationJobModel(jobID: jobID) }) {
            MigrationJobDetailContent(screen: $0)
        }
    }
}

private struct MigrationJobDetailContent: View {
    @Environment(AppModel.self) private var app

    let screen: MigrationJobModel

    var body: some View {
        List {
            if let job = screen.job {
                SettingsSection {
                    SettingsValueRow(StationMessages.main("migrate.title"), value: job.sourceName)
                    SettingsRow(StationMessages.shell("scrobbling.status")) { migrationStateTag(job.state) }
                    SettingsValueRow(StationMessages.shell("settings.tracks"), value: "\(job.manifest.trackCount)")
                }

                FormNoticeSection(message: job.error?.isEmpty == false ? job.error : nil)

                if job.state == .analyzed {
                    analyzedSelectionSection(job)
                } else {
                    controlsSection(job)
                }

                let reviewTracks = (job.tracks ?? []).filter { $0.state == .needsReview }
                if !reviewTracks.isEmpty {
                    reviewSection(reviewTracks)
                }
            } else {
                SettingsSection { SettingsLoadingRow() }
            }

            SettingsNoticeSection(notice: screen.runner.notice)
        }
        .settingsScreen(screen.job?.sourceName ?? StationMessages.main("migrate.title"))
        .task {
            screen.bind(app)
            await screen.pollWhileActive()
        }
        .refreshable { await screen.load() }
    }

    private func analyzedSelectionSection(_ job: MigrationJob) -> some View {
        @Bindable var form = screen
        return SettingsSection(StationMessages.native("migration.playlists")) {
            SettingsToggleRow(StationMessages.native("migration.includeLibrary"), isOn: $form.includeLibrary)
            ForEach(job.manifest.playlists, id: \.sourceId) { playlist in
                SettingsToggleRow(
                    playlist.name,
                    subtitle: "\(playlist.trackCount)",
                    isOn: Binding(
                        get: { screen.selectedPlaylists.contains(playlist.sourceId) },
                        set: { screen.setPlaylist(playlist.sourceId, selected: $0) }
                    )
                )
            }
            SettingsActionRow(StationMessages.native("migration.start")) {
                Task { await screen.start(job) }
            }
            .disabled(screen.runner.isWorking)
        }
    }

    private func controlsSection(_ job: MigrationJob) -> some View {
        SettingsSection {
            ForEach(job.counts.keys.sorted(), id: \.self) { key in
                if let count = job.counts[key], count > 0 {
                    SettingsValueRow(key.replacingOccurrences(of: "_", with: " ").capitalized, value: "\(count)")
                }
            }

            if job.state == .running || job.state == .queued {
                SettingsActionRow(StationMessages.native("migration.pause")) {
                    Task { await screen.control(action: "pause") }
                }
                .disabled(screen.runner.isWorking)
            } else if job.state == .paused {
                SettingsActionRow(StationMessages.native("migration.resume")) {
                    Task { await screen.control(action: "resume") }
                }
                .disabled(screen.runner.isWorking)
            }

            if job.state == .running || job.state == .paused || job.state == .queued {
                SettingsActionRow(StationMessages.native("migration.cancel"), role: .destructive) {
                    Task { await screen.control(action: "cancel") }
                }
                .disabled(screen.runner.isWorking)
            }
        }
    }

    private func reviewSection(_ rows: [MigrationTrackRow]) -> some View {
        SettingsSection(StationMessages.native("migration.reviewTracks")) {
            ForEach(rows, id: \.sourceKey) { row in
                let sourceTitle = row.source?["title"]?.stringValue ?? row.sourceKey
                let sourceArtist = row.source?["artist"]?.stringValue
                VStack(alignment: .leading, spacing: 6) {
                    Text(sourceTitle).themedFont(.title, weight: .semibold)
                    if let sourceArtist, !sourceArtist.isEmpty {
                        Text(sourceArtist).themedFont(.label, ink: .secondary)
                    }
                    ForEach(Array(row.candidates.prefix(3).enumerated()), id: \.offset) { _, candidate in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(candidate.title).themedFont(.label)
                                if let artist = candidate.artist {
                                    Text(artist).themedFont(.caption, ink: .secondary)
                                }
                            }
                            Spacer()
                            Button(StationMessages.native("migration.useMatch")) {
                                Task { await screen.decide(sourceKey: row.sourceKey, decision: .useCandidate(candidate)) }
                            }
                            .themedFont(.label, weight: .semibold)
                            .buttonStyle(.bordered)
                        }
                    }
                    Button(StationMessages.native("migration.skipTrack"), role: .destructive) {
                        Task { await screen.decide(sourceKey: row.sourceKey, decision: .skip) }
                    }
                    .themedFont(.label, ink: .danger)
                    .buttonStyle(.borderless)
                }
                .padding(.vertical, 4)
                .settingsRowChrome()
            }
        }
    }
}
