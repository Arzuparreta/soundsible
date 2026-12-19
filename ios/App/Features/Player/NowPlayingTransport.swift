import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

/// Previous / play / next (or the podcast skips), with shuffle and repeat on
/// either side when the stage shows them.
struct NowPlayingTransport: View {
    let showsShuffleAndRepeat: Bool

    @Environment(AppModel.self) private var app
    @Environment(PlaybackController.self) private var player
    @Environment(PreferencesStore.self) private var preferences
    private let design = DesignAppearance()

    var body: some View {
        HStack(spacing: 0) {
            if showsShuffleAndRepeat {
                PlayerGlyphButton(
                    .shuffle,
                    label: StationMessages.shell("nowPlaying.shuffle"),
                    isActive: player.isShuffled,
                    size: 22
                ) {
                    app.haptics.selection()
                    player.setShuffled(!player.isShuffled)
                }
                .frame(maxWidth: .infinity)
            }

            if player.isPodcast {
                skipButton(forward: false, seconds: Int(preferences.podcastSkipBackSec))
                    .frame(maxWidth: .infinity)
            } else {
                PlayerGlyphButton(.prevFilled, label: StationMessages.shell("common.prev"), size: 30) {
                    app.haptics.impact(.light)
                    player.previous()
                }
                .frame(maxWidth: .infinity)
            }

            PlayerPlayButton(
                isPlaying: player.isPlaying,
                label: player.isPlaying ? StationMessages.shell("common.pause") : StationMessages.shell("common.play")
            ) {
                app.haptics.impact(.medium)
                player.toggle()
            }

            if player.isPodcast {
                skipButton(forward: true, seconds: Int(preferences.podcastSkipForwardSec))
                    .frame(maxWidth: .infinity)
            } else {
                PlayerGlyphButton(.nextFilled, label: StationMessages.shell("common.next"), size: 30) {
                    app.haptics.impact(.light)
                    player.next()
                }
                .disabled(player.queue.upNext == nil)
                .opacity(player.queue.upNext == nil ? 0.4 : 1)
                .frame(maxWidth: .infinity)
            }

            if showsShuffleAndRepeat {
                PlayerGlyphButton(
                    .`repeat`,
                    label: StationMessages.shell("nowPlaying.repeat"),
                    isActive: player.repeatMode != .off,
                    size: 22
                ) {
                    app.haptics.selection()
                    player.repeatMode = player.repeatMode.next
                }
                .overlay(alignment: .topTrailing) {
                    if player.repeatMode == .one {
                        Text("1")
                            .font(design.font(.micro, weight: .bold))
                            .foregroundStyle(design.resolvedAccentInk.swiftUIColor)
                            .offset(x: -6, y: 8)
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func skipButton(forward: Bool, seconds: Int) -> some View {
        Button {
            app.haptics.impact(.light)
            if forward { player.podcast.skipForward() } else { player.podcast.skipBack() }
        } label: {
            Image(systemName: NowPlayingModel.skipSymbol(forward: forward, seconds: seconds))
                .font(.system(size: 28))
                .foregroundStyle(design.palette.inkPrimary.swiftUIColor)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(StationMessages.shell(forward ? "podcasts.skipForward" : "podcasts.skipBack"))
    }
}

/// Speed, sleep timer and Radio under the transport.
struct NowPlayingExtras: View {
    let interactions: PageInteractionController

    @Environment(AppModel.self) private var app
    @Environment(PlaybackController.self) private var player
    private let design = DesignAppearance()

    var body: some View {
        HStack(spacing: design.density.space2xl) {
            speedMenu
            sleepTimerMenu
            if app.session.capabilities.contains(.radio), let seed = player.current, seed.radioRef != nil {
                Button {
                    if player.radio.seed != nil {
                        player.radio.stop()
                    } else {
                        Task {
                            do { try await player.radio.start(from: seed) }
                            catch { interactions.actionFailure = error.localizedDescription }
                        }
                    }
                } label: {
                    IconView(.similarMusic, size: 22)
                        .foregroundStyle(player.radio.seed != nil
                            ? design.resolvedAccentInk.swiftUIColor
                            : design.palette.inkSecondary.swiftUIColor)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(StationMessages.shell("nowPlaying.radioQueue"))
            }
        }
    }

    private var speedMenu: some View {
        let presets: [Double] = player.isPodcast
            ? [0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0]
            : [0.75, 1.0, 1.25, 1.5, 2.0]
        let isCustom = abs(player.effectivePlaybackSpeed - 1.0) > 0.01
        return Menu {
            ForEach(presets, id: \.self) { rate in
                Button {
                    player.setPlaybackSpeed(rate)
                } label: {
                    if abs(player.effectivePlaybackSpeed - rate) < 0.01 {
                        Label("\(rate, specifier: "%.2g")x", systemImage: "checkmark")
                    } else {
                        Text("\(rate, specifier: "%.2g")x")
                    }
                }
            }
        } label: {
            Text("\(player.effectivePlaybackSpeed, specifier: "%.2g")x")
                .font(design.font(.label, weight: .semibold).monospacedDigit())
                .foregroundStyle(isCustom ? design.resolvedAccentInk.swiftUIColor : design.palette.inkSecondary.swiftUIColor)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(StationMessages.native("playback.speed"))
    }

    private var sleepTimerMenu: some View {
        let isOn = player.sleepTimer.remainingSec != nil || player.sleepTimer.endOfTrack
        return Menu {
            if isOn {
                Button(StationMessages.native("playback.sleepOff"), role: .destructive) {
                    player.sleepTimer.cancel()
                }
            }
            ForEach([15, 30, 45, 60], id: \.self) { mins in
                Button(StationMessages.native("playback.sleepMinutes", params: ["minutes": "\(mins)"])) {
                    player.sleepTimer.start(minutes: mins)
                }
            }
            Button(StationMessages.native("playback.sleepEndOfTrack")) {
                player.sleepTimer.stopAtEndOfTrack()
            }
        } label: {
            Image(systemName: isOn ? "moon.zzz.fill" : "moon.zzz")
                .font(.system(size: 20))
                .foregroundStyle(isOn ? design.resolvedAccentInk.swiftUIColor : design.palette.inkSecondary.swiftUIColor)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(StationMessages.native("playback.sleepTimer"))
    }
}
