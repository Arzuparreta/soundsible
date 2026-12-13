import SoundsibleContract
import SoundsibleCore
import SwiftUI

struct DownloaderPreferencesView: View {
    @Environment(AppModel.self) private var model
    @State private var preferences: DownloaderPreferences?
    @State private var pending: DownloaderPreferencesUpdate?
    @State private var loading = false
    @State private var failedLoad = false
    @State private var failedSave = false

    let owner: String

    private var isCurrent: Bool {
        model.downloaderPreferencesOwner == owner && !Task.isCancelled
    }

    var body: some View {
        Form {
            if model.downloaderPreferencesOwner == owner {
                if let preferences {
                    controls(preferences)
                        .disabled(loading || pending != nil || failedLoad || failedSave)
                }
                if loading || (preferences == nil && !failedLoad) {
                    ProgressView(StationMessages.shell("common.loading"))
                }
                if pending != nil {
                    ProgressView()
                }
                if failedLoad || failedSave {
                    Section {
                        Label(StationMessages.shell(failedSave ? "settings.toast.notSaved" : "common.loadFailed"),
                              systemImage: "exclamationmark.triangle")
                        Button(StationMessages.shell("common.retry")) { Task { await load() } }
                            .disabled(loading || pending != nil)
                    }
                }
            }
        }
        .navigationTitle(StationMessages.shell("settings.downloads"))
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
        .task(id: pending) {
            if let pending { await save(pending) }
        }
    }

    @ViewBuilder
    private func controls(_ preferences: DownloaderPreferences) -> some View {
        Section {
            Picker(StationMessages.shell("settings.quality"), selection: Binding(
                get: { preferences.quality },
                set: { request(DownloaderPreferencesUpdate(quality: $0)) }
            )) {
                Text(StationMessages.shell("settings.qualityLow")).tag(DownloadQuality.low)
                Text(StationMessages.shell("settings.qualityNormal")).tag(DownloadQuality.normal)
                Text(StationMessages.shell("settings.qualityHigh")).tag(DownloadQuality.high)
                if case .unknown = preferences.quality {
                    Text("Unknown").tag(preferences.quality)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityLabel(StationMessages.shell("settings.quality"))
        } header: {
            Text(StationMessages.shell("settings.quality"))
        } footer: {
            Text(StationMessages.shell("settings.note.quality"))
        }

        Section {
            Toggle(StationMessages.shell("settings.autoUpdateYtdlp"), isOn: Binding(
                get: { preferences.autoUpdateYtdlp },
                set: { request(DownloaderPreferencesUpdate(autoUpdateYtdlp: $0)) }
            ))
            Toggle(StationMessages.shell("settings.autoUpdateCurlCffi"), isOn: Binding(
                get: { preferences.autoUpdateCurlCffi },
                set: { request(DownloaderPreferencesUpdate(autoUpdateCurlCffi: $0)) }
            ))
        } header: {
            Text(StationMessages.shell("settings.group.updates"))
        } footer: {
            Text(StationMessages.shell("settings.note.updates"))
        }
    }

    private func request(_ update: DownloaderPreferencesUpdate) {
        guard isCurrent, preferences != nil, !loading, pending == nil, !failedLoad, !failedSave else { return }
        pending = update
    }

    private func load() async {
        guard isCurrent, !loading, pending == nil else { return }
        loading = true
        defer { loading = false }
        do {
            let confirmed = try await model.readDownloaderPreferences(owner: owner)
            guard isCurrent else { return }
            preferences = confirmed
            failedLoad = false
            failedSave = false
        } catch is CancellationError {
            return
        } catch {
            guard isCurrent else { return }
            if (error as? SoundsibleError) == .unauthorized { preferences = nil }
            failedLoad = true
        }
    }

    private func save(_ update: DownloaderPreferencesUpdate) async {
        defer { pending = nil }
        do {
            let confirmed = try await model.saveDownloaderPreferences(update, owner: owner)
            guard isCurrent else { return }
            preferences = confirmed
        } catch is CancellationError {
            return
        } catch {
            guard isCurrent else { return }
            if (error as? SoundsibleError) == .unauthorized { preferences = nil }
            failedSave = true
        }
    }
}
