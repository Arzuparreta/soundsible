import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct DownloadsSettingsView: View {
    private let fixture: DownloaderPreferences?

    /// `fixture` stands in for the station's preferences (previews and snapshots).
    init(fixture: DownloaderPreferences? = nil) {
        self.fixture = fixture
    }

    var body: some View {
        ScreenHost(make: { [fixture] in DownloadsSettingsModel(fixture: fixture) }) {
            DownloadsSettingsContent(screen: $0)
        }
    }
}

private struct DownloadsSettingsContent: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase

    let screen: DownloadsSettingsModel
    @State private var confirmClearQueue = false
    @State private var showLogs = false

    private var stationSettings: StationSettingsStore { app.stationSettings }

    var body: some View {
        @Bindable var form = screen
        List {
            if let owner = app.session.downloaderPreferencesScope {
                preferencesSections(owner: owner)
                    .id("dl-prefs-\(owner)")
            }

            if app.session.capabilities.contains(.downloadQueue), app.session.pairedConnection != nil {
                queueSection
                logsSection
            }
        }
        .settingsScreen(StationMessages.shell("settings.downloads"))
        .refreshable {
            if app.session.capabilities.contains(.downloadQueue) {
                await screen.refreshQueue()
            }
            if let owner = app.session.downloaderPreferencesScope {
                await screen.loadPreferences(owner: owner)
            }
        }
        .task(id: app.session.downloaderPreferencesScope) {
            screen.bind(app)
            if let owner = app.session.downloaderPreferencesScope {
                await screen.loadPreferences(owner: owner)
            }
        }
        .task(id: scenePhase) {
            screen.bind(app)
            guard scenePhase == .active, app.session.capabilities.contains(.downloadQueue) else { return }
            await screen.pollQueue()
        }
        .errorAlert(title: StationMessages.shell("settings.toast.notSaved"), message: $form.commandError)
        .confirmationDialog(
            StationMessages.main("downloads.clearQueue"),
            isPresented: $confirmClearQueue,
            titleVisibility: .visible
        ) {
            Button(StationMessages.main("downloads.clearQueue"), role: .destructive) {
                Task { await screen.clearAll() }
            }
            Button(StationMessages.shell("common.cancel"), role: .cancel) {}
        }
    }

    @ViewBuilder
    private func preferencesSections(owner: AccountScope) -> some View {
        if let preferences = screen.preferences {
            SettingsSection(StationMessages.shell("settings.quality"), footer: StationMessages.shell("settings.note.quality")) {
                Picker(StationMessages.shell("settings.quality"), selection: Binding(
                    get: { preferences.quality },
                    set: { quality in Task { await screen.updatePreferences(DownloaderPreferencesUpdate(quality: quality)) } }
                )) {
                    Text(StationMessages.shell("settings.qualityLow")).tag(DownloadQuality.low)
                    Text(StationMessages.shell("settings.qualityNormal")).tag(DownloadQuality.normal)
                    Text(StationMessages.shell("settings.qualityHigh")).tag(DownloadQuality.high)
                    if case .unknown = preferences.quality {
                        Text(preferences.quality.rawValue).tag(preferences.quality)
                    }
                }
                .pickerStyle(.segmented)
                .settingsRowChrome()
                .disabled(screen.prefsLocked)
            }

            SettingsSection(StationMessages.shell("settings.group.updates"), footer: StationMessages.shell("settings.note.updates")) {
                SettingsToggleRow(StationMessages.shell("settings.autoUpdateYtdlp"), isOn: Binding(
                    get: { preferences.autoUpdateYtdlp },
                    set: { value in Task { await screen.updatePreferences(DownloaderPreferencesUpdate(autoUpdateYtdlp: value)) } }
                ))
                SettingsToggleRow(StationMessages.shell("settings.autoUpdateCurlCffi"), isOn: Binding(
                    get: { preferences.autoUpdateCurlCffi },
                    set: { value in Task { await screen.updatePreferences(DownloaderPreferencesUpdate(autoUpdateCurlCffi: value)) } }
                ))
            }
            .disabled(screen.prefsLocked)
        } else if screen.loadingPrefs {
            SettingsSection { SettingsLoadingRow() }
        }

        if screen.prefsLoadFailed || screen.prefsSaveFailed {
            SettingsSection {
                SettingsRetryRow(
                    message: StationMessages.shell(screen.prefsSaveFailed ? "settings.toast.notSaved" : "common.loadFailed")
                ) {
                    Task { await screen.loadPreferences(owner: owner) }
                }
            }
        }
    }

    private var queueSection: some View {
        let jobs = stationSettings.downloadQueue?.jobs ?? []
        return SettingsSection(StationMessages.main("downloads.title")) {
            if let queueLoadError = screen.queueLoadError {
                SettingsRetryRow(message: queueLoadError) {
                    Task { await screen.refreshQueue() }
                }
            }

            if jobs.isEmpty && screen.queueLoadError == nil {
                if stationSettings.downloadQueue == nil {
                    SettingsLoadingRow()
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(StationMessages.main("downloads.emptyTitle")).themedFont(.label, weight: .semibold)
                        Text(StationMessages.main("downloads.emptyBody")).themedFont(.caption, ink: .secondary)
                    }
                    .padding(.vertical, 4)
                    .settingsRowChrome()
                }
            } else {
                ForEach(jobs, id: \.ref) { job in
                    jobRow(job)
                }

                if jobs.contains(where: { $0.status == .failed || $0.status == .interrupted }) {
                    SettingsActionRow(StationMessages.main("downloads.clearErrors")) {
                        Task { await screen.clearFailed() }
                    }
                }
                SettingsActionRow(StationMessages.main("downloads.clearQueue"), role: .destructive) {
                    confirmClearQueue = true
                }
            }
        }
    }

    private func jobRow(_ job: DownloadJob) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(job.title).themedFont(.title, weight: .semibold)
            if let subtitle = job.subtitle, !subtitle.isEmpty {
                Text(subtitle).themedFont(.label, ink: .secondary)
            }
            Text(statusText(of: job)).themedFont(.label)
            if job.status == .downloading {
                if let percent = job.progressPercent {
                    ProgressView(value: percent, total: 100)
                } else {
                    ProgressView()
                }
            }
            if let detail = job.detail, !detail.isEmpty {
                Text(detail).themedFont(.caption, ink: .secondary)
            }
            HStack {
                if job.actions.contains(.retryDownloadJob) {
                    Button(StationMessages.shell("common.retry")) {
                        Task { await screen.sendCommand(.retryDownloadJob, job) }
                    }
                    .themedFont(.label, ink: .accent)
                    .buttonStyle(.borderless)
                }
                if job.actions.contains(.cancelDownloadJob) {
                    let destructiveLabel = (job.status == .failed || job.status == .interrupted)
                        ? StationMessages.native("offline.remove")
                        : StationMessages.shell("common.cancel")
                    Button(destructiveLabel, role: .destructive) {
                        Task { await screen.sendCommand(.cancelDownloadJob, job) }
                    }
                    .themedFont(.label, ink: .danger)
                    .buttonStyle(.borderless)
                }
            }
            .disabled(screen.runningCommand)
        }
        .padding(.vertical, 2)
        .settingsRowChrome()
    }

    private var logsSection: some View {
        SettingsSection {
            DisclosureGroup(StationMessages.native("downloads.stationLogs"), isExpanded: $showLogs) {
                if stationSettings.downloadLogLines.isEmpty {
                    Text(StationMessages.native("downloads.emptyLogs")).themedFont(.caption, ink: .secondary)
                } else {
                    ForEach(Array(stationSettings.downloadLogLines.suffix(40).enumerated()), id: \.offset) { _, line in
                        Text(line).themedFont(.mono).textSelection(.enabled)
                    }
                }
            }
            .settingsRowChrome()
        }
    }

    private func statusText(of job: DownloadJob) -> String {
        switch job.status {
        case .pending:
            return StationMessages.main("downloads.phasePending")
        case .downloading:
            if case .processing = job.phase {
                return StationMessages.main("downloads.phaseProcessing")
            }
            if let percent = job.progressPercent {
                return StationMessages.main(
                    "downloads.phaseDownloadingPercent",
                    params: ["n": "\(Int(percent.rounded()))"]
                )
            }
            return StationMessages.main("downloads.phasePreparing")
        case .failed:
            return StationMessages.main("downloads.phaseFailed")
        case .interrupted:
            return StationMessages.main("downloads.phaseInterrupted")
        case let .unknown(raw):
            return raw
        }
    }
}
