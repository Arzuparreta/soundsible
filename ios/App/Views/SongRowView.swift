import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct SongRowView: View {
    let item: CarItem
    var index: Int? = nil
    var showArtwork: Bool = true
    var isPlaying: Bool = false
    var isDownloaded: Bool = false
    let onTap: () -> Void
    @ViewBuilder var menuContent: () -> AnyView

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onTap) {
                MediaRow(
                    title: item.title,
                    subtitle: item.subtitle,
                    index: showArtwork ? nil : index,
                    duration: item.durationSec,
                    isDownloaded: isDownloaded,
                    isPlaying: isPlaying,
                    offlineLabel: StationMessages.main("library.filterDownloaded")
                ) {
                    if showArtwork {
                        MediaArtwork(path: item.artworkURL, tier: .thumbnail, seed: item.title)
                            .frame(width: 44, height: 44)
                            .clipShape(.rect(cornerRadius: DesignTokens.radiusSm))
                    } else {
                        EmptyView()
                    }
                } trailing: {
                    EmptyView()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Menu {
                menuContent()
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("\(StationMessages.shell("common.more")): \(item.title)")
        }
        .contextMenu { menuContent() }
    }
}
