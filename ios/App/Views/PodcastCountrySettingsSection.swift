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

struct PodcastCountrySettingsSection: View {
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
            if loading || model.isSavingPodcastCountry {
                ProgressView()
            }
            if loadFailed {
                Text(StationMessages.shell("common.loadFailed")).foregroundStyle(.secondary)
                Button(StationMessages.shell("common.retry")) { loadAttempt += 1 }
            }
            if writeFailed {
                Text(StationMessages.shell("settings.toast.notSaved")).foregroundStyle(.secondary)
            }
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
        guard model.podcastDirectoryOwner == owner, case let .paired(station) = model.phase else { return }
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
