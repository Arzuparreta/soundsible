import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

/// The capsule above the tab bar: cover, title, a thin progress line, and
/// play / pause with next. The tab bar draws the capsule's material.
struct MiniPlayerBar: View {
    @Environment(AppModel.self) private var model
    @Environment(PlaybackController.self) private var player
    @State private var cache = CurrentDisplayCache()
    let onTap: () -> Void
    let onConnect: () -> Void
    private let design = DesignAppearance()

    private var isRemote: Bool {
        player.remote.control.target != .local
    }

    var body: some View {
        let resolved = cache.display(for: player.current) { model.collectionStore.collection }
        let title = isRemote ? player.remote.displayTitle : resolved.title
        let subtitle = isRemote ? player.remote.displaySubtitle : (player.playbackError ?? resolved.artist)
        let artworkPath: MediaPath? = isRemote ? nil : resolved.artwork
        let playing = isRemote ? player.remote.isPlaying : player.isPlaying
        let failed = !isRemote && player.playbackError != nil
        let ink = design.palette.inkPrimary.swiftUIColor

        HStack(spacing: design.density.spaceMd) {
            Button(action: onTap) {
                HStack(spacing: design.density.spaceMd) {
                    MediaArtwork(path: artworkPath, tier: .thumbnail, seed: title)
                        .frame(width: 36, height: 36)
                        .clipShape(.rect(cornerRadius: DesignTokens.radiusXs))
                        .overlay {
                            RoundedRectangle(cornerRadius: DesignTokens.radiusXs)
                                .stroke(design.palette.hairlineSoft.swiftUIColor, lineWidth: 1)
                        }

                    VStack(alignment: .leading, spacing: design.density.space2xs) {
                        Text(title)
                            .font(design.font(.label, weight: .semibold))
                            .foregroundStyle(ink)
                            .lineLimit(1)
                        Text(subtitle)
                            .font(design.font(.caption))
                            .foregroundStyle(failed
                                ? design.palette.danger.swiftUIColor
                                : design.palette.inkSecondary.swiftUIColor)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(StationMessages.shell("nowPlaying.panel.stage"))

            if model.session.capabilities.contains(.remote) {
                Button(action: onConnect) {
                    IconView(.device, size: design.density.iconMd)
                        .foregroundStyle(isRemote
                            ? design.resolvedAccentInk.swiftUIColor
                            : design.palette.inkSecondary.swiftUIColor)
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(StationMessages.shell("deviceSheet.title"))
            }

            Button {
                model.haptics.impact(.light)
                if isRemote {
                    Task {
                        _ = await player.remote.send(name: playing ? "transport.pause" : "transport.play")
                    }
                } else {
                    player.toggle()
                }
            } label: {
                IconView(playing ? .pauseFilled : .playFilled, size: 22)
                    .foregroundStyle(ink)
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(playing
                ? StationMessages.shell("common.pause")
                : StationMessages.shell("common.play"))

            Button {
                model.haptics.impact(.light)
                if isRemote {
                    Task { _ = await player.remote.send(name: "transport.next") }
                } else {
                    player.next()
                }
            } label: {
                IconView(.nextFilled, size: 22)
                    .foregroundStyle(ink)
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(StationMessages.shell("common.next"))
            .disabled(!isRemote && player.queue.upNext == nil)
            .opacity(!isRemote && player.queue.upNext == nil ? 0.4 : 1)
        }
        .padding(.horizontal, design.density.spaceLg)
        .padding(.top, design.density.spaceSm)
        .padding(.bottom, design.density.spaceMd)
        .overlay(alignment: .bottom) {
            if !isRemote {
                MiniProgressLine()
                    .padding(.horizontal, design.density.spaceXl)
                    .padding(.bottom, design.density.spaceXs)
            }
        }
    }
}

/// The thin progress line under the mini player. It is its own view so the
/// position tick re-renders it alone and not the whole bar.
private struct MiniProgressLine: View {
    @Environment(PlaybackController.self) private var player
    private let design = DesignAppearance()

    var body: some View {
        let duration = player.durationSec ?? 0
        let fraction = duration > 0 ? min(1, max(0, player.positionSec / duration)) : 0
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(design.palette.hairlineStrong.swiftUIColor)
                Capsule()
                    .fill(design.resolvedAccent.swiftUIColor)
                    .frame(width: geometry.size.width * fraction)
            }
        }
        .frame(height: 2)
        .accessibilityHidden(true)
    }
}
