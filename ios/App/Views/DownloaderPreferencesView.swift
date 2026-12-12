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
                    ProgressView("Loading…")
                }
                if pending != nil {
                    ProgressView("Saving…")
                }
                if failedLoad || failedSave {
                    Section {
                        Label(failedSave ? "Could not save" : "Could not load. Please try again.",
                              systemImage: "exclamationmark.triangle")
                        Button("Refresh") { Task { await load() } }
                            .disabled(loading || pending != nil)
                    }
                }
            }
        }
        .navigationTitle("Downloads")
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
            Picker("Quality", selection: Binding(
                get: { preferences.quality },
                set: { request(DownloaderPreferencesUpdate(quality: $0)) }
            )) {
                Text("Low").tag(DownloadQuality.low)
                Text("Normal").tag(DownloadQuality.normal)
                Text("High").tag(DownloadQuality.high)
                if case .unknown = preferences.quality {
                    Text("Unknown").tag(preferences.quality)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityLabel("Quality")
        } header: {
            Text("Quality")
        } footer: {
            Text("Applies to new downloads. Higher quality means larger files.")
        }

        Section {
            Toggle("Auto-update yt-dlp", isOn: Binding(
                get: { preferences.autoUpdateYtdlp },
                set: { request(DownloaderPreferencesUpdate(autoUpdateYtdlp: $0)) }
            ))
            Toggle("Auto-update web compatibility (curl-cffi)", isOn: Binding(
                get: { preferences.autoUpdateCurlCffi },
                set: { request(DownloaderPreferencesUpdate(autoUpdateCurlCffi: $0)) }
            ))
        } header: {
            Text("Updates")
        } footer: {
            Text("Keeps downloads working when the sources change. Leave these on unless you pin versions yourself.")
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
