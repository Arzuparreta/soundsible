import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct PlaybackSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(PlaybackController.self) private var player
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
                speedStepper(
                    title: StationMessages.native("playback.musicSpeed"),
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
                    range: 0.5...2.5
                )

                speedStepper(
                    title: StationMessages.native("playback.podcastSpeed"),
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
                    range: 0.5...3.0
                )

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
                        set: { player.podcast.updateSkipPreferences(back: $0, forward: preferences.podcastSkipForwardSec) }
                    ),
                    in: 5...90,
                    step: 5
                ) {
                    LabeledContent(
                        StationMessages.native("podcasts.skipBack"),
                        value: StationMessages.native("playback.seconds", params: ["n": "\(Int(preferences.podcastSkipBackSec))"])
                    )
                }

                Stepper(
                    value: Binding(
                        get: { preferences.podcastSkipForwardSec },
                        set: { player.podcast.updateSkipPreferences(back: preferences.podcastSkipBackSec, forward: $0) }
                    ),
                    in: 5...90,
                    step: 5
                ) {
                    LabeledContent(
                        StationMessages.native("podcasts.skipForward"),
                        value: StationMessages.native("playback.seconds", params: ["n": "\(Int(preferences.podcastSkipForwardSec))"])
                    )
                }
            } header: {
                Text(StationMessages.main("nav.podcasts"))
            }

            Section {
                Toggle(isOn: $prefs.hapticsEnabled) {
                    ToggleSubtitleLabel(
                        title: StationMessages.shell("settings.haptics"),
                        subtitle: StationMessages.native("haptics.subtitle")
                    )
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

    private func speedStepper(title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        Stepper(value: value, in: range, step: 0.05) {
            LabeledContent(title, value: String(format: "%.2gx", value.wrappedValue))
        }
    }

    private var showsStationSection: Bool {
        player.autoplay.canEditDefault
            || model.session.capabilities.contains(.playbackSettings)
            || model.session.canUseDj
    }

    @ViewBuilder
    private var stationSyncedSection: some View {
        Section {
            if player.autoplay.canEditDefault {
                if player.autoplay.accountDefault != nil {
                    Toggle(isOn: Binding(
                        get: { player.autoplay.accountDefault ?? false },
                        set: { player.autoplay.setDefault($0) }
                    )) {
                        ToggleSubtitleLabel(
                            title: StationMessages.shell("settings.autoplay"),
                            subtitle: StationMessages.shell("settings.note.autoplay")
                        )
                    }
                    .disabled(player.autoplay.isLoadingDefault || player.autoplay.isSavingDefault
                        || player.autoplay.settingsError == "common.loadFailed")
                } else if player.autoplay.isLoadingDefault {
                    HStack {
                        Text(StationMessages.shell("settings.autoplay"))
                        Spacer()
                        ProgressView()
                    }
                }
            }

            if model.session.capabilities.contains(.playbackSettings),
               let settings = stationSettings.playbackSettings {
                Toggle(isOn: Binding(
                    get: { settings.volumeLeveling },
                    set: { enabled in
                        Task {
                            await saveStationSetting(logLabel: "Volume leveling update") { station in
                                try await stationSettings.setVolumeLeveling(enabled, using: model.client, station: station)
                                player.loudness.setEnabled(enabled)
                            }
                        }
                    }
                )) {
                    ToggleSubtitleLabel(
                        title: StationMessages.shell("settings.volumeLeveling"),
                        subtitle: StationMessages.shell("settings.note.volumeLeveling")
                    )
                }
                .disabled(stationSettings.isSavingPlayback)
            }

            if model.session.capabilities.contains(.playbackSettings) || model.session.canUseDj,
               let settings = stationSettings.playbackSettings {
                Toggle(isOn: Binding(
                    get: { settings.djMixing },
                    set: { enabled in
                        Task {
                            await saveStationSetting(logLabel: "DJ mixing update") { station in
                                try await stationSettings.setDjMixing(enabled, using: model.client, station: station)
                                player.dj.syncServerMixing(enabled)
                            }
                        }
                    }
                )) {
                    ToggleSubtitleLabel(
                        title: StationMessages.shell("settings.djMixing"),
                        subtitle: StationMessages.shell("settings.note.djMixing")
                    )
                }
                .disabled(stationSettings.isSavingPlayback)
            }

            if let autoplayError = player.autoplay.settingsError {
                Text(StationMessages.shell(autoplayError))
                    .foregroundStyle(.secondary)
                if autoplayError == "common.loadFailed" {
                    Button(StationMessages.shell("common.retry")) { player.autoplay.refreshDefault() }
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
        player.autoplay.refreshDefault()
        guard let station = model.session.pairedConnection,
              model.session.capabilities.contains(.playbackSettings) || model.session.canUseDj else { return }
        await stationSettings.refreshPlaybackSettings(using: model.client, station: station)
        if let settings = stationSettings.playbackSettings {
            player.loudness.setEnabled(settings.volumeLeveling)
            player.dj.syncServerMixing(settings.djMixing)
        }
    }

    private func saveStationSetting(
        logLabel: String,
        save: @MainActor (ServerConnection) async throws -> Void
    ) async {
        guard let station = model.session.pairedConnection else { return }
        stationWriteError = nil
        do {
            try await save(station)
        } catch {
            Log.playback.error("\(logLabel, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            stationWriteError = StationMessages.shell("settings.toast.notSaved")
        }
    }
}

private struct ToggleSubtitleLabel: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
