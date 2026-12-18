import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct MiniPlayerBar: View {
    @Environment(AppModel.self) private var model
    @Environment(PlaybackController.self) private var player
    let onTap: () -> Void
    let onConnect: () -> Void

    private var isRemote: Bool {
        player.remote.control.target != .local
    }

    var body: some View {
        let resolved = CurrentTrackDisplay(item: player.current, collection: model.collectionStore.collection)
        let title = isRemote ? player.remote.displayTitle : resolved.title
        let subtitle = isRemote ? player.remote.displaySubtitle : (player.playbackError ?? resolved.artist)
        let artworkPath: MediaPath? = isRemote ? nil : resolved.artwork
        let playing = isRemote ? player.remote.isPlaying : player.isPlaying

        HStack(spacing: 12) {
            Button(action: onTap) {
                HStack(spacing: 10) {
                    MediaArtwork(path: artworkPath, tier: .thumbnail, seed: title)
                        .frame(width: 32, height: 32)
                        .clipShape(.rect(cornerRadius: DesignTokens.radiusXs))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle((!isRemote && player.playbackError != nil) ? .red : .secondary)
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
                    Image(systemName: isRemote ? "hifispeaker.and.homepod.fill" : "hifispeaker.and.homepod")
                        .font(.subheadline)
                        .foregroundStyle(isRemote ? Color.accentColor : .secondary)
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
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .font(.title3)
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
                Image(systemName: "forward.fill").font(.title3)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(StationMessages.shell("common.next"))
            .disabled(!isRemote && player.queue.upNext == nil)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}
