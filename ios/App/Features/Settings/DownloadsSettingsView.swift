import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct DownloadsSettingsView: View {
    private struct JobCommand: Equatable {
        let verb: CommandVerb
        let ref: Ref
    }

    @Environment(AppModel.self) private var model
    @Environment(StationSettingsStore.self) private var stationSettings
    @Environment(\.scenePhase) private var scenePhase

    @State private var preferences: DownloaderPreferences?
    @State private var pendingPrefUpdate: DownloaderPreferencesUpdate?
    @State private var loadingPrefs = false
    @State private var prefsLoadFailed = false
    @State private var prefsSaveFailed = false

    @State private var queueLoadError: String?
    @State private var commandError: String?
    @State private var pendingCommand: JobCommand?
    @State private var isRefreshingQueue = false
    @State private var confirmClearQueue = false
    @State private var showLogs = false

    var body: some View {
        Form {
            if let owner = model.session.downloaderPreferencesScope {
                preferencesSection(owner: owner)
                    .id("dl-prefs-\(owner)")
            }

            if model.session.capabilities.contains(.downloadQueue), let station = model.session.pairedConnection {
                queueSection(station: station)
                logsSection
            }
        }
        .navigationTitle(StationMessages.shell("settings.downloads"))
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            if let station = model.session.pairedConnection, model.session.capabilities.contains(.downloadQueue) {
                await refreshQueue(using: station)
            }
            if let owner = model.session.downloaderPreferencesScope {
                await loadPreferences(owner: owner)
            }
        }
        .task(id: model.session.downloaderPreferencesScope) {
            if let owner = model.session.downloaderPreferencesScope {
                await loadPreferences(owner: owner)
            }
        }
        .task(id: pendingPrefUpdate) {
            if let pendingPrefUpdate, let owner = model.session.downloaderPreferencesScope {
                await savePreferences(pendingPrefUpdate, owner: owner)
            }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active,
                  let station = model.session.pairedConnection,
                  model.session.capabilities.contains(.downloadQueue) else { return }
            while !Task.isCancelled {
                await refreshQueue(using: station)
                do {
                    try await Task.sleep(for: .seconds(3))
                } catch {
                    return
                }
            }
        }
        .task(id: pendingCommand) {
            if let pendingCommand {
                await runQueueCommand(pendingCommand)
            }
        }
        .errorAlert(title: StationMessages.shell("settings.toast.notSaved"), message: $commandError)
        .confirmationDialog(
            StationMessages.main("downloads.clearQueue"),
            isPresented: $confirmClearQueue,
            titleVisibility: .visible
        ) {
            Button(StationMessages.main("downloads.clearQueue"), role: .destructive) {
                Task { await clearAllQueue() }
            }
            Button(StationMessages.shell("common.cancel"), role: .cancel) {}
        }
    }

    @ViewBuilder
    private func preferencesSection(owner: AccountScope) -> some View {
        if let preferences {
            Section {
                Picker(StationMessages.shell("settings.quality"), selection: Binding(
                    get: { preferences.quality },
                    set: { requestPrefUpdate(DownloaderPreferencesUpdate(quality: $0)) }
                )) {
                    Text(StationMessages.shell("settings.qualityLow")).tag(DownloadQuality.low)
                    Text(StationMessages.shell("settings.qualityNormal")).tag(DownloadQuality.normal)
                    Text(StationMessages.shell("settings.qualityHigh")).tag(DownloadQuality.high)
                    if case .unknown = preferences.quality {
                        Text(preferences.quality.rawValue).tag(preferences.quality)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(loadingPrefs || pendingPrefUpdate != nil || prefsLoadFailed || prefsSaveFailed)
            } header: {
                Text(StationMessages.shell("settings.quality"))
            } footer: {
                Text(StationMessages.shell("settings.note.quality"))
            }

            Section {
                Toggle(StationMessages.shell("settings.autoUpdateYtdlp"), isOn: Binding(
                    get: { preferences.autoUpdateYtdlp },
                    set: { requestPrefUpdate(DownloaderPreferencesUpdate(autoUpdateYtdlp: $0)) }
                ))
                Toggle(StationMessages.shell("settings.autoUpdateCurlCffi"), isOn: Binding(
                    get: { preferences.autoUpdateCurlCffi },
                    set: { requestPrefUpdate(DownloaderPreferencesUpdate(autoUpdateCurlCffi: $0)) }
                ))
            } header: {
                Text(StationMessages.shell("settings.group.updates"))
            } footer: {
                Text(StationMessages.shell("settings.note.updates"))
            }
            .disabled(loadingPrefs || pendingPrefUpdate != nil || prefsLoadFailed || prefsSaveFailed)
        } else if loadingPrefs {
            Section {
                ProgressView(StationMessages.shell("common.loading"))
            }
        }

        if prefsLoadFailed || prefsSaveFailed {
            Section {
                FormNoticeBanner(
                    tone: .warning,
                    message: StationMessages.shell(prefsSaveFailed ? "settings.toast.notSaved" : "common.loadFailed")
                )
                Button(StationMessages.shell("common.retry")) {
                    Task { await loadPreferences(owner: owner) }
                }
            }
        }
    }

    @ViewBuilder
    private func queueSection(station: ServerConnection) -> some View {
        let jobs = stationSettings.downloadQueue?.jobs ?? []
        Section {
            if let queueLoadError {
                FormNoticeBanner(tone: .warning, message: queueLoadError)
                Button(StationMessages.shell("common.retry")) {
                    Task { await refreshQueue(using: station) }
                }
            }

            if jobs.isEmpty && queueLoadError == nil {
                if stationSettings.downloadQueue == nil {
                    ProgressView(StationMessages.shell("common.loading"))
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(StationMessages.main("downloads.emptyTitle"))
                            .font(.subheadline.weight(.semibold))
                        Text(StationMessages.main("downloads.emptyBody"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            } else {
                ForEach(jobs, id: \.ref) { job in
                    jobRow(job)
                }

                let hasFailed = jobs.contains { $0.status == .failed || $0.status == .interrupted }
                if hasFailed {
                    Button(StationMessages.main("downloads.clearErrors")) {
                        Task { await clearFailedQueue() }
                    }
                }
                Button(StationMessages.main("downloads.clearQueue"), role: .destructive) {
                    confirmClearQueue = true
                }
            }
        } header: {
            Text(StationMessages.main("downloads.title"))
        }
    }

    private func jobRow(_ job: DownloadJob) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(job.title).font(.headline)
            if let subtitle = job.subtitle, !subtitle.isEmpty {
                Text(subtitle).foregroundStyle(.secondary)
            }
            Text(statusText(of: job))
                .font(.subheadline)
            if job.status == .downloading {
                if let percent = job.progressPercent {
                    ProgressView(value: percent, total: 100)
                } else {
                    ProgressView()
                }
            }
            if let detail = job.detail, !detail.isEmpty {
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            HStack {
                if job.actions.contains(.retryDownloadJob) {
                    Button(StationMessages.shell("common.retry")) {
                        requestQueueCommand(.retryDownloadJob, job)
                    }
                    .buttonStyle(.borderless)
                }
                if job.actions.contains(.cancelDownloadJob) {
                    let destructiveLabel = (job.status == .failed || job.status == .interrupted)
                        ? StationMessages.native("offline.remove")
                        : StationMessages.shell("common.cancel")
                    Button(destructiveLabel, role: .destructive) {
                        requestQueueCommand(.cancelDownloadJob, job)
                    }
                    .buttonStyle(.borderless)
                }
            }
            .disabled(pendingCommand != nil)
        }
        .padding(.vertical, 2)
    }

    private var logsSection: some View {
        Section {
            DisclosureGroup(StationMessages.native("downloads.stationLogs"), isExpanded: $showLogs) {
                if stationSettings.downloadLogLines.isEmpty {
                    Text(StationMessages.native("downloads.emptyLogs"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(stationSettings.downloadLogLines.suffix(40).enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.caption2.monospaced())
                            .textSelection(.enabled)
                    }
                }
            }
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

    private func requestPrefUpdate(_ update: DownloaderPreferencesUpdate) {
        guard preferences != nil, !loadingPrefs, pendingPrefUpdate == nil, !prefsLoadFailed, !prefsSaveFailed else {
            return
        }
        pendingPrefUpdate = update
    }

    private func loadPreferences(owner: AccountScope) async {
        guard model.session.downloaderPreferencesScope == owner, !loadingPrefs, pendingPrefUpdate == nil else { return }
        loadingPrefs = true
        defer { loadingPrefs = false }
        do {
            let loaded = try await model.accountSettings.readDownloaderPreferences(scope: owner)
            guard model.session.downloaderPreferencesScope == owner else { return }
            preferences = loaded
            prefsLoadFailed = false
            prefsSaveFailed = false
        } catch is CancellationError {
            return
        } catch {
            guard model.session.downloaderPreferencesScope == owner else { return }
            Log.network.error("Downloader preferences load failed: \(error.localizedDescription, privacy: .public)")
            prefsLoadFailed = true
        }
    }

    private func savePreferences(_ update: DownloaderPreferencesUpdate, owner: AccountScope) async {
        defer { pendingPrefUpdate = nil }
        guard model.session.downloaderPreferencesScope == owner else { return }
        prefsSaveFailed = false
        do {
            let confirmed = try await model.accountSettings.saveDownloaderPreferences(update, scope: owner)
            guard model.session.downloaderPreferencesScope == owner else { return }
            preferences = confirmed
        } catch is CancellationError {
            return
        } catch {
            guard model.session.downloaderPreferencesScope == owner else { return }
            Log.network.error("Downloader preferences save failed: \(error.localizedDescription, privacy: .public)")
            prefsSaveFailed = true
        }
    }

    private func refreshQueue(using station: ServerConnection) async {
        guard !isRefreshingQueue else { return }
        isRefreshingQueue = true
        defer { isRefreshingQueue = false }
        do {
            try await stationSettings.refreshDownloadQueue(using: model.client, station: station)
            queueLoadError = nil
        } catch is CancellationError {
            return
        } catch {
            Log.network.error("Download queue refresh failed: \(error.localizedDescription, privacy: .public)")
            queueLoadError = error.localizedDescription
        }
    }

    private func requestQueueCommand(_ verb: CommandVerb, _ job: DownloadJob) {
        guard pendingCommand == nil else { return }
        pendingCommand = JobCommand(verb: verb, ref: job.ref)
    }

    private func runQueueCommand(_ cmd: JobCommand) async {
        defer { pendingCommand = nil }
        await performQueueMutation(logLabel: "Download command") { station in
            _ = try await model.client.sendCommand(cmd.verb, CommandRequest(ref: cmd.ref), using: station)
        }
    }

    private func clearFailedQueue() async {
        await performQueueMutation(logLabel: "Clear failed downloads") { station in
            _ = try await model.client.clearFailedDownloads(using: station)
        }
    }

    private func clearAllQueue() async {
        await performQueueMutation(logLabel: "Clear download queue") { station in
            try await model.client.clearAllDownloads(using: station)
        }
    }

    private func performQueueMutation(
        logLabel: String,
        operation: @MainActor (ServerConnection) async throws -> Void
    ) async {
        guard let station = model.session.pairedConnection else { return }
        do {
            try await operation(station)
            await refreshQueue(using: station)
        } catch is CancellationError {
            return
        } catch {
            Log.network.error("\(logLabel, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            commandError = error.localizedDescription
        }
    }
}
