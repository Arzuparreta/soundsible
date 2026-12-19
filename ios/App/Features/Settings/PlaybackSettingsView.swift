import AppIntents
import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct PlaybackSettingsView: View {
    var body: some View {
        ScreenHost(make: PlaybackSettingsModel.init) { PlaybackSettingsViewContent(screen: $0) }
    }
}

private struct PlaybackSettingsViewContent: View {
    @Environment(AppModel.self) private var app

    let screen: PlaybackSettingsModel

    private var player: PlaybackController { app.player }
    private var preferences: PreferencesStore { app.preferences }
    private var stationSettings: StationSettingsStore { app.stationSettings }

    var body: some View {
        @Bindable var prefs = app.preferences
        List {
            if screen.showsStationSection {
                stationSyncedSection
            }

            SettingsSection(StationMessages.shell("settings.playback")) {
                speedStepper(
                    title: StationMessages.native("playback.musicSpeed"),
                    value: Binding(get: { preferences.musicSpeed }, set: { screen.setMusicSpeed($0) }),
                    range: 0.5...2.5
                )
                speedStepper(
                    title: StationMessages.native("playback.podcastSpeed"),
                    value: Binding(get: { preferences.podcastSpeed }, set: { screen.setPodcastSpeed($0) }),
                    range: 0.5...3.0
                )
                SettingsStepperRow(
                    title: StationMessages.native("playback.crossfade"),
                    value: player.crossfadeSeconds == 0
                        ? StationMessages.native("playback.off")
                        : StationMessages.native("playback.seconds", params: ["n": "\(Int(player.crossfadeSeconds))"]),
                    number: Binding(get: { player.crossfadeSeconds }, set: { player.crossfadeSeconds = $0 }),
                    range: 0...12,
                    step: 1
                )
            }

            SettingsSection(StationMessages.main("nav.podcasts")) {
                SettingsStepperRow(
                    title: StationMessages.native("podcasts.skipBack"),
                    value: StationMessages.native("playback.seconds", params: ["n": "\(Int(preferences.podcastSkipBackSec))"]),
                    number: Binding(get: { preferences.podcastSkipBackSec }, set: { screen.setSkipBack($0) }),
                    range: 5...90,
                    step: 5
                )
                SettingsStepperRow(
                    title: StationMessages.native("podcasts.skipForward"),
                    value: StationMessages.native("playback.seconds", params: ["n": "\(Int(preferences.podcastSkipForwardSec))"]),
                    number: Binding(get: { preferences.podcastSkipForwardSec }, set: { screen.setSkipForward($0) }),
                    range: 5...90,
                    step: 5
                )
            }

            SettingsSection(StationMessages.native("haptics.title"), footer: StationMessages.shell("settings.note.haptics")) {
                SettingsToggleRow(
                    StationMessages.shell("settings.haptics"),
                    subtitle: StationMessages.native("haptics.subtitle"),
                    isOn: $prefs.hapticsEnabled
                )
            }

            SettingsSection(StationMessages.native("siri.settingsTitle"), footer: StationMessages.native("siri.settingsFooter")) {
                SiriTipView(intent: ContinueListeningIntent())
                SiriTipView(intent: SearchAndPlayIntent())
                ShortcutsLink()
                    .frame(maxWidth: .infinity)
            }
        }
        .settingsScreen(StationMessages.shell("settings.playback"))
        .task {
            screen.bind(app)
            await screen.load()
        }
    }

    private func speedStepper(title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        SettingsStepperRow(
            title: title,
            value: String(format: "%.2gx", value.wrappedValue),
            number: value,
            range: range,
            step: 0.05
        )
    }

    @ViewBuilder
    private var stationSyncedSection: some View {
        SettingsSection(StationMessages.shell("settings.group.upNext")) {
            if player.autoplay.canEditDefault {
                if player.autoplay.accountDefault != nil {
                    SettingsToggleRow(
                        StationMessages.shell("settings.autoplay"),
                        subtitle: StationMessages.shell("settings.note.autoplay"),
                        isOn: Binding(
                            get: { player.autoplay.accountDefault ?? false },
                            set: { player.autoplay.setDefault($0) }
                        )
                    )
                    .disabled(player.autoplay.isLoadingDefault || player.autoplay.isSavingDefault
                        || player.autoplay.settingsError == "common.loadFailed")
                } else if player.autoplay.isLoadingDefault {
                    SettingsRow(StationMessages.shell("settings.autoplay")) { ProgressView() }
                }
            }

            if app.session.capabilities.contains(.playbackSettings),
               let settings = stationSettings.playbackSettings {
                SettingsToggleRow(
                    StationMessages.shell("settings.volumeLeveling"),
                    subtitle: StationMessages.shell("settings.note.volumeLeveling"),
                    isOn: Binding(
                        get: { settings.volumeLeveling },
                        set: { enabled in Task { await screen.setVolumeLeveling(enabled) } }
                    )
                )
                .disabled(stationSettings.isSavingPlayback)
            }

            if app.session.capabilities.contains(.playbackSettings) || app.session.canUseDj,
               let settings = stationSettings.playbackSettings {
                SettingsToggleRow(
                    StationMessages.shell("settings.djMixing"),
                    subtitle: StationMessages.shell("settings.note.djMixing"),
                    isOn: Binding(
                        get: { settings.djMixing },
                        set: { enabled in Task { await screen.setDjMixing(enabled) } }
                    )
                )
                .disabled(stationSettings.isSavingPlayback)
            }

            if let autoplayError = player.autoplay.settingsError {
                if autoplayError == "common.loadFailed" {
                    SettingsRetryRow(message: StationMessages.shell(autoplayError)) { player.autoplay.refreshDefault() }
                } else {
                    SettingsCaptionRow(StationMessages.shell(autoplayError))
                }
            }

            if let stationWriteError = screen.stationWriteError {
                Text(stationWriteError).themedFont(.caption, ink: .danger).settingsRowChrome()
            }
        }
    }
}
