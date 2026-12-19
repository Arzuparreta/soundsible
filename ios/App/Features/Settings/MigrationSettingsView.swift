import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI
import UniformTypeIdentifiers

struct MigrationSettingsView: View {
    var body: some View {
        ScreenHost(make: MigrationSettingsModel.init) { MigrationSettingsViewContent(screen: $0) }
    }
}

private struct MigrationSettingsViewContent: View {
    @Environment(AppModel.self) private var app

    let screen: MigrationSettingsModel
    @State private var pickingFile = false

    var body: some View {
        List {
            SettingsSection(StationMessages.main("migrate.title"), footer: StationMessages.native("migration.emptyNote")) {
                SettingsActionRow(StationMessages.native("migration.chooseFile")) {
                    pickingFile = true
                }
                .disabled(screen.runner.isWorking || app.session.pairedConnection == nil)

                if screen.runner.isWorking {
                    SettingsLoadingRow()
                }
            }

            SettingsNoticeSection(notice: screen.runner.notice)

            SettingsSection(StationMessages.native("migration.jobs")) {
                if app.stationSettings.migrationJobs.isEmpty {
                    SettingsCaptionRow(StationMessages.shell("settings.importNote"))
                } else {
                    ForEach(app.stationSettings.migrationJobs, id: \.id) { job in
                        NavigationLink {
                            MigrationJobDetailView(jobID: job.id)
                        } label: {
                            SettingsRow(job.sourceName, subtitle: job.provider.capitalized) {
                                migrationStateTag(job.state)
                            }
                        }
                    }
                }
            }
        }
        .settingsScreen(StationMessages.main("migrate.title"))
        .task {
            screen.bind(app)
            await screen.refresh()
        }
        .refreshable { await screen.refresh() }
        .fileImporter(
            isPresented: $pickingFile,
            allowedContentTypes: [.json, .zip, .commaSeparatedText, .data],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case let .success(urls):
                if let url = urls.first {
                    Task { await screen.upload(fileURL: url) }
                }
            case let .failure(error):
                Log.network.error("Migration file picker failed: \(error.localizedDescription, privacy: .public)")
                screen.runner.setError(error.localizedDescription)
            }
        }
    }
}

func migrationStateTag(_ state: MigrationJobState) -> StatusTag {
    let tone: DesignStatusTone = switch state {
    case .completed: .success
    case .running, .queued: .accent
    case .needsReview, .partial, .paused: .warning
    case .failed, .cancelled: .danger
    case .analyzed, .unknown: .neutral
    }
    return StatusTag(state.rawValue.replacingOccurrences(of: "_", with: " "), tone: tone)
}
