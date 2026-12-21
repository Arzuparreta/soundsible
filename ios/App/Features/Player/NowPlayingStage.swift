import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

/// The normal player: artwork, title and artist, scrubber and transport.
struct NowPlayingStage: View {
    let resolved: CurrentTrackDisplay
    let model: NowPlayingModel
    let interactions: PageInteractionController

    @Environment(PlaybackController.self) private var player
    private let design = DesignAppearance()

    var body: some View {
        GeometryReader { geometry in
            let artworkSize = min(360, max(0, geometry.size.width - 64), max(144, geometry.size.height * 0.42))
            ScrollView {
                VStack(spacing: design.density.spaceXl) {
                    artwork(size: artworkSize)
                    TrackTitleBlock(resolved: resolved)
                    VStack(spacing: design.density.spaceMd) {
                        PlayerPositionScrubber()
                        NowPlayingTransport(showsShuffleAndRepeat: true)
                    }
                    NowPlayingExtras(interactions: interactions)
                    SystemVolumeSlider()
                        .frame(height: 32)
                }
                .padding(.horizontal, design.density.spaceXl + design.density.spaceXs)
                .padding(.vertical, design.density.spaceMd)
                .frame(minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .modifier(ReportsNowPlayingScrollTop())
        }
    }

    private func artwork(size: CGFloat) -> some View {
        MediaArtwork(path: resolved.artwork, tier: .hero, seed: resolved.title.isEmpty ? player.current?.title : resolved.title)
            .frame(width: size, height: size)
            .clipShape(.rect(cornerRadius: DesignTokens.radiusMd))
            .overlay {
                RoundedRectangle(cornerRadius: DesignTokens.radiusMd)
                    .stroke(design.palette.hairlineSoft.swiftUIColor, lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.28), radius: 18, y: 8)
    }
}

/// Title, artist, the status tags and the playback error.
struct TrackTitleBlock: View {
    let resolved: CurrentTrackDisplay

    @Environment(PlaybackController.self) private var player
    private let design = DesignAppearance()

    var body: some View {
        VStack(spacing: design.density.spaceXs) {
            Text(player.current == nil ? StationMessages.shell("nowPlaying.nothingPlaying") : resolved.title)
                .font(design.font(.h1, weight: .bold))
                .foregroundStyle(design.palette.inkPrimary.swiftUIColor)
                .multilineTextAlignment(.center)
                .lineLimit(2)
            if player.current != nil, !resolved.artist.isEmpty {
                Text(resolved.artist)
                    .font(design.font(.body))
                    .foregroundStyle(design.palette.inkSecondary.swiftUIColor)
                    .multilineTextAlignment(.center)
                    .lineLimit(1)
            }
            NowPlayingStatusTags()
            if let error = player.playbackError {
                Text(error)
                    .font(design.font(.label))
                    .foregroundStyle(design.palette.danger.swiftUIColor)
                    .multilineTextAlignment(.center)
            }
        }
    }
}

private struct NowPlayingStatusTags: View {
    @Environment(PlaybackController.self) private var player

    var body: some View {
        HStack(spacing: 8) {
            if player.loudness.isEnabled, !player.isPodcast, let item = player.current,
               LoudnessPolicy.isMeasured(lufs: item.loudnessLufs, peakDbtp: item.loudnessPeakDbtp) {
                let db = LoudnessPolicy.levelGainDb(lufs: item.loudnessLufs, peakDbtp: item.loudnessPeakDbtp)
                StatusTag(
                    StationMessages.native("playback.loudnessActive", params: ["db": String(format: "%.1f", db)]),
                    tone: .neutral,
                    systemImage: "waveform.path.ecg"
                )
            }
            if let rem = player.sleepTimer.remainingSec {
                StatusTag(
                    StationMessages.native("playback.sleepRemaining", params: ["time": DurationFormatter.formatClock(Double(rem))]),
                    tone: .warning,
                    systemImage: "moon.zzz"
                )
            } else if player.sleepTimer.endOfTrack {
                StatusTag(StationMessages.native("playback.sleepEndOfTrack"), tone: .warning, systemImage: "moon.zzz")
            }
        }
    }
}

/// The only view that reads the playback position, so the tick re-renders the
/// scrubber and its times and nothing around them.
struct PlayerPositionScrubber: View {
    @Environment(PlaybackController.self) private var player

    var body: some View {
        PlayerScrubber(
            position: player.positionSec,
            duration: player.durationSec,
            label: StationMessages.shell("nowPlaying.seekLabel"),
            format: DurationFormatter.formatClock
        ) { target in
            player.seek(to: target)
        }
    }
}
