import SoundsibleContract
import SoundsibleCore
import SwiftUI

struct PodcastCountryPicker: View {
    let countries: [String]
    @Binding var country: String
    @Environment(\.locale) private var locale

    var body: some View {
        let options = countries.map { code in
            (code: code, name: locale.localizedString(forRegionCode: code.uppercased()) ?? code.uppercased())
        }.sorted { $0.name.compare($1.name, locale: locale) == .orderedAscending }
        Picker(StationMessages.shell("podcasts.country"), selection: $country) {
            ForEach(options, id: \.code) { option in
                Text(option.name).tag(option.code)
            }
        }
    }
}

struct DiscoveryPodcastSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            if let owner = model.discoverySettingsOwner {
                RecommendationSettingsFormSection(owner: owner)
                    .id("rec-\(owner)")
            }

            if let owner = model.podcastDirectoryOwner {
                PodcastCountryFormSection(owner: owner)
                    .id("pod-\(owner)")
            }

            if let owner = model.searchHistoryOwner {
                SearchHistoryFormSection(owner: owner)
                    .id("hist-\(owner)")
            }
        }
        .navigationTitle(StationMessages.shell("settings.discovery"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct RecommendationSettingsFormSection: View {
    let owner: String

    @Environment(AppModel.self) private var model
    @State private var learning: Bool?
    @State private var pendingLearning: Bool?
    @State private var loading = false
    @State private var loadAttempt = 0
    @State private var loadFailed = false
    @State private var writeFailed = false
    @State private var confirmReset = false
    @State private var resetDone = false
    @State private var pendingResetKey: UUID?

    private var disabled: Bool { loading || loadFailed || model.isSavingDiscoverySettings }

    var body: some View {
        Section {
            if let learning {
                Toggle(isOn: Binding(
                    get: { pendingLearning ?? learning },
                    set: { updateLearning($0) }
                )) {
                    Text(StationMessages.shell("settings.learnActivity"))
                }
                .disabled(disabled)

                Button(StationMessages.shell("settings.resetLearning"), role: .destructive) {
                    confirmReset = true
                }
                .disabled(disabled)
            }
            DiscoverySettingStatusRows(
                isBusy: loading || model.isSavingDiscoverySettings,
                loadFailed: loadFailed,
                writeFailed: writeFailed,
                doneMessage: resetDone ? StationMessages.main("settings.resetLearningDone") : nil,
                onRetry: { loadAttempt += 1 }
            )
        } header: {
            Text(StationMessages.shell("settings.group.recommendations"))
        } footer: {
            Text(StationMessages.shell("settings.learnActivityNote"))
        }
        .task(id: loadAttempt) { await load() }
        .onChange(of: model.discoveryRevision) {
            loadAttempt += 1
        }
        .confirmationDialog(
            StationMessages.shell("settings.resetLearning"),
            isPresented: $confirmReset,
            titleVisibility: .visible
        ) {
            Button(StationMessages.shell("settings.resetLearning"), role: .destructive) {
                updateLearning(nil)
            }
            Button(StationMessages.shell("common.cancel"), role: .cancel) {}
        } message: {
            Text(StationMessages.shell("settings.resetLearningConfirm"))
        }
    }

    private func load() async {
        guard model.discoverySettingsOwner == owner,
              let station = model.pairedConnection else { return }
        loading = true
        loadFailed = false
        defer { if !Task.isCancelled { loading = false } }
        do {
            let settings = try await model.client.discoverySettings(using: station)
            guard !Task.isCancelled, model.discoverySettingsOwner == owner else { return }
            learning = settings.learningEnabled
        } catch {
            guard !Task.isCancelled, model.discoverySettingsOwner == owner else { return }
            Log.network.error("Discovery settings load failed: \(error.localizedDescription, privacy: .public)")
            loadFailed = true
        }
    }

    private func updateLearning(_ enabled: Bool?) {
        guard !disabled, enabled == nil || enabled != learning else { return }
        let key = enabled == nil ? (pendingResetKey ?? UUID()) : UUID()
        if enabled == nil { pendingResetKey = key }
        pendingLearning = enabled
        writeFailed = false
        resetDone = false
        Task {
            defer { pendingLearning = nil }
            do {
                try await model.updateDiscoveryLearning(enabled, owner: owner, key: key)
                if let enabled {
                    learning = enabled
                } else {
                    pendingResetKey = nil
                    resetDone = true
                }
            } catch is CancellationError {
                return
            } catch {
                guard model.discoverySettingsOwner == owner else { return }
                Log.network.error("Discovery settings update failed: \(error.localizedDescription, privacy: .public)")
                writeFailed = true
            }
        }
    }
}

private struct PodcastCountryFormSection: View {
    let owner: String

    @Environment(AppModel.self) private var model
    @State private var settings: PodcastCountrySettingsResponse?
    @State private var loadAttempt = 0
    @State private var loading = false
    @State private var loadFailed = false
    @State private var writeFailed = false

    var body: some View {
        Section {
            if let settings {
                PodcastCountryPicker(countries: settings.countries, country: Binding(
                    get: { self.settings?.country ?? settings.country },
                    set: { country in Task { await save(country) } }
                ))
                .disabled(loading || loadFailed || model.isSavingPodcastCountry || !model.canWriteLibrary)
            }
            DiscoverySettingStatusRows(
                isBusy: loading || model.isSavingPodcastCountry,
                loadFailed: loadFailed,
                writeFailed: writeFailed,
                onRetry: { loadAttempt += 1 }
            )
        } header: {
            Text(StationMessages.main("nav.podcasts"))
        } footer: {
            Text(StationMessages.shell("podcasts.countryHint"))
        }
        .task(id: loadAttempt) { await load() }
        .onChange(of: model.podcastCountryRevision) {
            if let country = model.changedPodcastCountry, settings?.countries.contains(country) == true {
                settings?.country = country
            }
            loadAttempt += 1
        }
    }

    private func load() async {
        guard model.podcastDirectoryOwner == owner, let station = model.pairedConnection else { return }
        let revision = model.podcastCountryRevision
        loading = true
        loadFailed = false
        defer { if !Task.isCancelled { loading = false } }
        do {
            let response = try await model.client.podcastCountrySettings(using: station)
            guard !Task.isCancelled, model.podcastDirectoryOwner == owner,
                  revision == model.podcastCountryRevision else { return }
            settings = response
        } catch {
            guard !Task.isCancelled, model.podcastDirectoryOwner == owner else { return }
            Log.network.error("Podcast country read failed: \(error.localizedDescription, privacy: .public)")
            loadFailed = true
        }
    }

    private func save(_ country: String) async {
        guard let settings, settings.country != country, settings.countries.contains(country),
              !loading, !loadFailed, !model.isSavingPodcastCountry else { return }
        writeFailed = false
        do {
            try await model.updatePodcastCountry(country, owner: owner)
            self.settings?.country = country
        } catch is CancellationError {
            return
        } catch {
            guard model.podcastDirectoryOwner == owner else { return }
            Log.network.error("Podcast country save failed: \(error.localizedDescription, privacy: .public)")
            writeFailed = true
        }
    }
}

private struct SearchHistoryFormSection: View {
    @AppStorage private var savedHistory: Data
    @State private var cleared = false

    init(owner: String) {
        _savedHistory = AppStorage(wrappedValue: Data(), SearchHistoryStorage.historyKey(owner: owner))
    }

    private var history: RecentMusicSearches {
        SearchHistoryStorage.decode(savedHistory)
    }

    var body: some View {
        Section {
            Toggle(isOn: Binding(
                get: { history.enabled },
                set: { enabled in update { $0.setEnabled(enabled) } }
            )) {
                Text(StationMessages.shell("settings.searchHistory"))
            }

            Button(StationMessages.native("search.clearHistory"), role: .destructive) {
                update { $0.clear() }
                cleared = true
            }
            .disabled(history.queries.isEmpty)

            if cleared && history.queries.isEmpty {
                Text(StationMessages.native("common.done"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text(StationMessages.shell("settings.group.searchHistory"))
        } footer: {
            Text(StationMessages.shell("settings.note.searchHistory"))
        }
    }

    private func update(_ change: (inout RecentMusicSearches) -> Void) {
        SearchHistoryStorage.mutate($savedHistory, change)
    }
}

private struct DiscoverySettingStatusRows: View {
    let isBusy: Bool
    let loadFailed: Bool
    let writeFailed: Bool
    var doneMessage: String? = nil
    let onRetry: () -> Void

    var body: some View {
        if isBusy {
            ProgressView()
        }
        if loadFailed {
            Text(StationMessages.shell("common.loadFailed"))
                .foregroundStyle(.secondary)
            Button(StationMessages.shell("common.retry"), action: onRetry)
        }
        if writeFailed {
            Text(StationMessages.shell("settings.toast.notSaved"))
                .foregroundStyle(.secondary)
        }
        if let doneMessage {
            Text(doneMessage)
                .foregroundStyle(.secondary)
        }
    }
}
