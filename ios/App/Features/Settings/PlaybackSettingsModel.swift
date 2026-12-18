import Foundation
import SoundsibleContract
import SoundsibleCore

/// Playback preferences: what stays on the phone, and what the station keeps
/// for the account (autoplay, volume leveling, DJ mixing).
@MainActor
@Observable
final class PlaybackSettingsModel {
    private(set) var stationWriteError: String?
    private var app: AppModel?

    func bind(_ app: AppModel) {
        self.app = app
    }

    var showsStationSection: Bool {
        guard let app else { return false }
        return app.player.autoplay.canEditDefault
            || app.session.capabilities.contains(.playbackSettings)
            || app.session.canUseDj
    }

    // MARK: - Speeds and skips

    func setMusicSpeed(_ value: Double) {
        guard let app else { return }
        let clamped = (max(0.5, min(2.5, value)) * 20).rounded() / 20
        app.preferences.musicSpeed = clamped
        if !app.player.isPodcast && app.player.current != nil {
            app.player.setPlaybackSpeed(clamped)
        }
    }

    func setPodcastSpeed(_ value: Double) {
        guard let app else { return }
        let clamped = (max(0.5, min(3.0, value)) * 20).rounded() / 20
        app.preferences.podcastSpeed = clamped
        if app.player.isPodcast && app.player.current != nil {
            app.player.setPlaybackSpeed(clamped)
        }
    }

    func setSkipBack(_ seconds: Double) {
        guard let app else { return }
        app.player.podcast.updateSkipPreferences(back: seconds, forward: app.preferences.podcastSkipForwardSec)
    }

    func setSkipForward(_ seconds: Double) {
        guard let app else { return }
        app.player.podcast.updateSkipPreferences(back: app.preferences.podcastSkipBackSec, forward: seconds)
    }

    // MARK: - Station-synced settings

    func load() async {
        guard let app else { return }
        app.player.autoplay.refreshDefault()
        guard let station = app.session.pairedConnection,
              app.session.capabilities.contains(.playbackSettings) || app.session.canUseDj else { return }
        await app.stationSettings.refreshPlaybackSettings(using: app.client, station: station)
        if let settings = app.stationSettings.playbackSettings {
            app.player.loudness.setEnabled(settings.volumeLeveling)
            app.player.dj.syncServerMixing(settings.djMixing)
        }
    }

    func setVolumeLeveling(_ enabled: Bool) async {
        await save(logLabel: "Volume leveling update") { app, station in
            try await app.stationSettings.setVolumeLeveling(enabled, using: app.client, station: station)
            app.player.loudness.setEnabled(enabled)
        }
    }

    func setDjMixing(_ enabled: Bool) async {
        await save(logLabel: "DJ mixing update") { app, station in
            try await app.stationSettings.setDjMixing(enabled, using: app.client, station: station)
            app.player.dj.syncServerMixing(enabled)
        }
    }

    private func save(
        logLabel: String,
        _ operation: @MainActor (AppModel, ServerConnection) async throws -> Void
    ) async {
        guard let app, let station = app.session.pairedConnection else { return }
        stationWriteError = nil
        do {
            try await operation(app, station)
        } catch {
            Log.playback.error("\(logLabel, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            stationWriteError = StationMessages.shell("settings.toast.notSaved")
        }
    }
}
