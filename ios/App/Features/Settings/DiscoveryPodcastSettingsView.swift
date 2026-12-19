import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct DiscoveryPodcastSettingsView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        List {
            if let owner = app.session.discoverySettingsScope {
                RecommendationSettingsSection(owner: owner)
                    .id("rec-\(owner)")
            }

            if let owner = app.session.podcastDirectoryScope {
                PodcastCountrySection(owner: owner)
                    .id("pod-\(owner)")
            }

            if let owner = app.session.searchHistoryOwner {
                SearchHistorySection(owner: owner)
                    .id("hist-\(owner)")
            }
        }
        .settingsScreen(StationMessages.shell("settings.discovery"))
    }
}

private struct RecommendationSettingsSection: View {
    let owner: AccountScope

    var body: some View {
        ScreenHost(make: { [owner] in RecommendationSettingsModel(owner: owner) }) {
            RecommendationSettingsContent(screen: $0)
        }
    }
}

private struct RecommendationSettingsContent: View {
    @Environment(AppModel.self) private var app
    let screen: RecommendationSettingsModel
    @State private var loadAttempt = 0

    var body: some View {
        @Bindable var form = screen
        SettingsSection(
            StationMessages.shell("settings.group.recommendations"),
            footer: StationMessages.shell("settings.learnActivityNote")
        ) {
            if let learning = screen.learning {
                SettingsToggleRow(StationMessages.shell("settings.learnActivity"), isOn: Binding(
                    get: { screen.pendingLearning ?? learning },
                    set: { value in Task { await screen.updateLearning(value) } }
                ))
                .disabled(screen.disabled)

                SettingsActionRow(StationMessages.shell("settings.resetLearning"), role: .destructive) {
                    screen.confirmReset = true
                }
                .disabled(screen.disabled)
            }
            SettingsStatusRows(
                isBusy: screen.isBusy,
                loadFailed: screen.loadFailed,
                writeFailed: screen.writeFailed,
                doneMessage: screen.resetDone ? StationMessages.main("settings.resetLearningDone") : nil,
                onRetry: { loadAttempt += 1 }
            )
        }
        .task(id: loadAttempt) {
            screen.bind(app)
            await screen.load()
        }
        .onChange(of: app.accountSettings.discoveryRevision) { loadAttempt += 1 }
        .confirmationDialog(
            StationMessages.shell("settings.resetLearning"),
            isPresented: $form.confirmReset,
            titleVisibility: .visible
        ) {
            Button(StationMessages.shell("settings.resetLearning"), role: .destructive) {
                Task { await screen.updateLearning(nil) }
            }
            Button(StationMessages.shell("common.cancel"), role: .cancel) {}
        } message: {
            Text(StationMessages.shell("settings.resetLearningConfirm"))
        }
    }
}

private struct PodcastCountrySection: View {
    let owner: AccountScope

    var body: some View {
        ScreenHost(make: { [owner] in PodcastCountryModel(owner: owner) }) {
            PodcastCountryContent(screen: $0)
        }
    }
}

private struct PodcastCountryContent: View {
    @Environment(AppModel.self) private var app
    let screen: PodcastCountryModel
    @State private var loadAttempt = 0

    var body: some View {
        SettingsSection(StationMessages.main("nav.podcasts"), footer: StationMessages.shell("podcasts.countryHint")) {
            if let settings = screen.settings {
                PodcastCountryPicker(countries: settings.countries, country: Binding(
                    get: { screen.settings?.country ?? settings.country },
                    set: { country in Task { await screen.save(country) } }
                ))
                .settingsRowChrome()
                .disabled(screen.disabled)
            }
            SettingsStatusRows(
                isBusy: screen.isBusy,
                loadFailed: screen.loadFailed,
                writeFailed: screen.writeFailed,
                onRetry: { loadAttempt += 1 }
            )
        }
        .task(id: loadAttempt) {
            screen.bind(app)
            await screen.load()
        }
        .onChange(of: app.accountSettings.podcastCountryRevision) {
            Task { await screen.countryChangedElsewhere() }
        }
    }
}

private struct SearchHistorySection: View {
    @AppStorage private var savedHistory: Data
    @State private var cleared = false

    init(owner: String) {
        _savedHistory = AppStorage(wrappedValue: Data(), PreferenceKeys.searchHistory(owner: owner))
    }

    private var history: RecentMusicSearches {
        SearchHistoryStorage.decode(savedHistory)
    }

    var body: some View {
        SettingsSection(
            StationMessages.shell("settings.group.searchHistory"),
            footer: StationMessages.shell("settings.note.searchHistory")
        ) {
            SettingsToggleRow(StationMessages.shell("settings.searchHistory"), isOn: Binding(
                get: { history.enabled },
                set: { enabled in update { $0.setEnabled(enabled) } }
            ))

            SettingsActionRow(StationMessages.native("search.clearHistory"), role: .destructive) {
                update { $0.clear() }
                cleared = true
            }
            .disabled(history.queries.isEmpty)

            if cleared && history.queries.isEmpty {
                SettingsCaptionRow(StationMessages.native("common.done"))
            }
        }
    }

    private func update(_ change: (inout RecentMusicSearches) -> Void) {
        SearchHistoryStorage.mutate($savedHistory, change)
    }
}

private struct SettingsStatusRows: View {
    let isBusy: Bool
    let loadFailed: Bool
    let writeFailed: Bool
    var doneMessage: String? = nil
    let onRetry: () -> Void

    var body: some View {
        if isBusy {
            SettingsLoadingRow()
        }
        if loadFailed {
            SettingsRetryRow(message: StationMessages.shell("common.loadFailed"), onRetry: onRetry)
        }
        if writeFailed {
            SettingsCaptionRow(StationMessages.shell("settings.toast.notSaved"))
        }
        if let doneMessage {
            SettingsCaptionRow(doneMessage)
        }
    }
}
