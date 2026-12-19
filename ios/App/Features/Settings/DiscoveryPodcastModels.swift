import Foundation
import SoundsibleContract
import SoundsibleCore

/// The station's recommendation learning switch: its value, the pending
/// write, and the reset of what was learned.
@MainActor
@Observable
final class RecommendationSettingsModel {
    private(set) var learning: Bool?
    private(set) var pendingLearning: Bool?
    private(set) var loadFailed = false
    private(set) var writeFailed = false
    private(set) var resetDone = false
    var confirmReset = false

    private let owner: AccountScope
    private let loads = ScopedTask()
    private var pendingResetKey: UUID?
    private var app: AppModel?

    init(owner: AccountScope) {
        self.owner = owner
    }

    func bind(_ app: AppModel) {
        self.app = app
    }

    var loading: Bool { loads.isRunning(in: owner) }
    var isBusy: Bool { loading || (app?.accountSettings.isSavingDiscoverySettings ?? false) }
    var disabled: Bool { loading || loadFailed || (app?.accountSettings.isSavingDiscoverySettings ?? false) }

    func load() async {
        guard let app, app.session.discoverySettingsScope == owner,
              let station = app.session.pairedConnection else { return }
        loadFailed = false
        let client = app.client
        do {
            let settings = try await loads.run(in: owner) { try await client.discoverySettings(using: station) }
            guard !Task.isCancelled, app.session.discoverySettingsScope == owner else { return }
            learning = settings.learningEnabled
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, app.session.discoverySettingsScope == owner else { return }
            Log.network.error("Discovery settings load failed: \(error.localizedDescription, privacy: .public)")
            loadFailed = true
        }
    }

    func updateLearning(_ enabled: Bool?) async {
        guard let app, !disabled, enabled == nil || enabled != learning else { return }
        let key = enabled == nil ? (pendingResetKey ?? UUID()) : UUID()
        if enabled == nil { pendingResetKey = key }
        pendingLearning = enabled
        writeFailed = false
        resetDone = false
        defer { pendingLearning = nil }
        do {
            try await app.accountSettings.updateDiscoveryLearning(enabled, scope: owner, key: key)
            if let enabled {
                learning = enabled
            } else {
                pendingResetKey = nil
                resetDone = true
            }
        } catch is CancellationError {
            return
        } catch {
            guard app.session.discoverySettingsScope == owner else { return }
            Log.network.error("Discovery settings update failed: \(error.localizedDescription, privacy: .public)")
            writeFailed = true
        }
    }
}

/// The podcast directory's country: its value and saving a new one.
@MainActor
@Observable
final class PodcastCountryModel {
    var settings: PodcastCountrySettingsResponse?
    private(set) var loadFailed = false
    private(set) var writeFailed = false

    private let owner: AccountScope
    private let loads = ScopedTask()
    private var app: AppModel?

    init(owner: AccountScope) {
        self.owner = owner
    }

    func bind(_ app: AppModel) {
        self.app = app
    }

    var loading: Bool { loads.isRunning(in: owner) }
    private var saving: Bool { app?.accountSettings.isSavingPodcastCountry ?? false }
    var isBusy: Bool { loading || saving }
    var disabled: Bool { loading || loadFailed || saving || !(app?.session.canWriteLibrary ?? false) }

    func load() async {
        guard let app, app.session.podcastDirectoryScope == owner, let station = app.session.pairedConnection else { return }
        let revision = app.accountSettings.podcastCountryRevision
        loadFailed = false
        let client = app.client
        do {
            let response = try await loads.run(in: owner) { try await client.podcastCountrySettings(using: station) }
            guard !Task.isCancelled, app.session.podcastDirectoryScope == owner,
                  revision == app.accountSettings.podcastCountryRevision else { return }
            settings = response
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, app.session.podcastDirectoryScope == owner else { return }
            Log.network.error("Podcast country read failed: \(error.localizedDescription, privacy: .public)")
            loadFailed = true
        }
    }

    /// The directory changed elsewhere: take its country and read again.
    func countryChangedElsewhere() async {
        if let country = app?.accountSettings.changedPodcastCountry, settings?.countries.contains(country) == true {
            settings?.country = country
        }
        await load()
    }

    func save(_ country: String) async {
        guard let app, let settings, settings.country != country, settings.countries.contains(country),
              !loading, !loadFailed, !saving else { return }
        writeFailed = false
        do {
            try await app.accountSettings.updatePodcastCountry(country, scope: owner)
            self.settings?.country = country
        } catch is CancellationError {
            return
        } catch {
            guard app.session.podcastDirectoryScope == owner else { return }
            Log.network.error("Podcast country save failed: \(error.localizedDescription, privacy: .public)")
            writeFailed = true
        }
    }
}
