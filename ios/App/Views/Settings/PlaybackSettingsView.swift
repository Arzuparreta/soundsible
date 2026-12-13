import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct PlaybackSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(PlayerModel.self) private var player
    @Environment(PreferencesStore.self) private var preferences
    @Environment(StationSettingsStore.self) private var stationSettings

    @State private var stationWriteError: String?

    var body: some View {
        @Bindable var prefs = preferences
        Form {
            if showsStationSection {
                stationSyncedSection
            }

            Section {
                Stepper(
                    value: Binding(
                        get: { preferences.musicSpeed },
                        set: { value in
                            let clamped = (max(0.5, min(2.5, value)) * 20).rounded() / 20
                            preferences.musicSpeed = clamped
                            if !player.isPodcast && player.current != nil {
                                player.setPlaybackSpeed(clamped)
                            }
                        }
                    ),
                    in: 0.5...2.5,
                    step: 0.05
                ) {
                    LabeledContent(
                        StationMessages.native("playback.musicSpeed"),
                        value: String(format: "%.2gx", preferences.musicSpeed)
                    )
                }

                Stepper(
                    value: Binding(
                        get: { preferences.podcastSpeed },
                        set: { value in
                            let clamped = (max(0.5, min(3.0, value)) * 20).rounded() / 20
                            preferences.podcastSpeed = clamped
                            if player.isPodcast && player.current != nil {
                                player.setPlaybackSpeed(clamped)
                            }
                        }
                    ),
                    in: 0.5...3.0,
                    step: 0.05
                ) {
                    LabeledContent(
                        StationMessages.native("playback.podcastSpeed"),
                        value: String(format: "%.2gx", preferences.podcastSpeed)
                    )
                }

                Stepper(
                    value: Binding(
                        get: { player.crossfadeSeconds },
                        set: { player.crossfadeSeconds = $0 }
                    ),
                    in: 0...12,
                    step: 1
                ) {
                    LabeledContent(StationMessages.native("playback.crossfade")) {
                        Text(
                            player.crossfadeSeconds == 0
                                ? StationMessages.native("playback.off")
                                : StationMessages.native("playback.seconds", params: ["n": "\(Int(player.crossfadeSeconds))"])
                        )
                    }
                }
            } header: {
                Text(StationMessages.shell("settings.playback"))
            }

            Section {
                Stepper(
                    value: Binding(
                        get: { preferences.podcastSkipBackSec },
                        set: { player.updatePodcastSkipPreferences(back: $0, forward: preferences.podcastSkipForwardSec) }
                    ),
                    in: 5...90,
                    step: 5
                ) {
                    LabeledContent(
                        StationMessages.shell("podcasts.skipBack"),
                        value: StationMessages.native("playback.seconds", params: ["n": "\(Int(preferences.podcastSkipBackSec))"])
                    )
                }

                Stepper(
                    value: Binding(
                        get: { preferences.podcastSkipForwardSec },
                        set: { player.updatePodcastSkipPreferences(back: preferences.podcastSkipBackSec, forward: $0) }
                    ),
                    in: 5...90,
                    step: 5
                ) {
                    LabeledContent(
                        StationMessages.shell("podcasts.skipForward"),
                        value: StationMessages.native("playback.seconds", params: ["n": "\(Int(preferences.podcastSkipForwardSec))"])
                    )
                }
            } header: {
                Text(StationMessages.main("nav.podcasts"))
            } footer: {
                Text(StationMessages.shell("podcasts.skipBack"))
            }

            Section {
                Toggle(isOn: $prefs.hapticsEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(StationMessages.shell("settings.haptics"))
                        Text(StationMessages.native("haptics.subtitle"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text(StationMessages.native("haptics.title"))
            } footer: {
                Text(StationMessages.shell("settings.note.haptics"))
            }
        }
        .navigationTitle(StationMessages.shell("settings.playback"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadStationSettings() }
    }

    private var showsStationSection: Bool {
        player.canEditAutoplayDefault
            || model.capabilities.contains(.playbackSettings)
            || model.canUseDj
    }

    @ViewBuilder
    private var stationSyncedSection: some View {
        Section {
            if player.canEditAutoplayDefault {
                if player.autoplayDefault != nil {
                    Toggle(isOn: Binding(
                        get: { player.autoplayDefault ?? false },
                        set: { player.setAutoplayDefault($0) }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(StationMessages.shell("settings.autoplay"))
                            Text(StationMessages.shell("settings.note.autoplay"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .disabled(player.isLoadingAutoplayDefault || player.isSavingAutoplayDefault
                        || player.autoplaySettingsError == "common.loadFailed")
                } else if player.isLoadingAutoplayDefault {
                    HStack {
                        Text(StationMessages.shell("settings.autoplay"))
                        Spacer()
                        ProgressView()
                    }
                }
            }

            if model.capabilities.contains(.playbackSettings),
               let settings = stationSettings.playbackSettings {
                Toggle(isOn: Binding(
                    get: { settings.volumeLeveling },
                    set: { enabled in Task { await saveVolumeLeveling(enabled) } }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(StationMessages.shell("settings.volumeLeveling"))
                        Text(StationMessages.shell("settings.note.volumeLeveling"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(stationSettings.isSavingPlayback)
            }

            if model.capabilities.contains(.playbackSettings) || model.canUseDj,
               let settings = stationSettings.playbackSettings {
                Toggle(isOn: Binding(
                    get: { settings.djMixing },
                    set: { enabled in Task { await saveDjMixing(enabled) } }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(StationMessages.shell("settings.djMixing"))
                        Text(StationMessages.shell("settings.note.djMixing"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(stationSettings.isSavingPlayback)
            }

            if let autoplayError = player.autoplaySettingsError {
                Text(StationMessages.shell(autoplayError))
                    .foregroundStyle(.secondary)
                if autoplayError == "common.loadFailed" {
                    Button(StationMessages.shell("common.retry")) { player.refreshAutoplayDefault() }
                }
            }

            if let stationWriteError {
                Text(stationWriteError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        } header: {
            Text(StationMessages.shell("settings.group.upNext"))
        }
    }

    private func loadStationSettings() async {
        player.refreshAutoplayDefault()
        guard case let .paired(station) = model.phase,
              model.capabilities.contains(.playbackSettings) || model.canUseDj else { return }
        await stationSettings.refreshPlaybackSettings(using: model.client, station: station)
        if let settings = stationSettings.playbackSettings {
            player.setVolumeLevelingEnabled(settings.volumeLeveling)
            player.syncServerDjMixing(settings.djMixing)
        }
    }

    private func saveVolumeLeveling(_ enabled: Bool) async {
        guard case let .paired(station) = model.phase else { return }
        stationWriteError = nil
        do {
            try await stationSettings.setVolumeLeveling(enabled, using: model.client, station: station)
            player.setVolumeLevelingEnabled(enabled)
        } catch {
            Log.playback.error("Volume leveling update failed: \(error.localizedDescription, privacy: .public)")
            stationWriteError = StationMessages.shell("settings.toast.notSaved")
        }
    }

    private func saveDjMixing(_ enabled: Bool) async {
        guard case let .paired(station) = model.phase else { return }
        stationWriteError = nil
        do {
            try await stationSettings.setDjMixing(enabled, using: model.client, station: station)
            player.syncServerDjMixing(enabled)
        } catch {
            Log.playback.error("DJ mixing update failed: \(error.localizedDescription, privacy: .public)")
            stationWriteError = StationMessages.shell("settings.toast.notSaved")
        }
    }
}
