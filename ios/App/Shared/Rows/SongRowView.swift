import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct SongRowView<MenuContent: View>: View {
    let item: PlayableItem
    var index: Int? = nil
    var showArtwork: Bool = true
    var isPlaying: Bool = false
    var isDownloaded: Bool = false
    let onTap: () -> Void
    @ViewBuilder var menuContent: () -> MenuContent

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onTap) {
                Group {
                    if showArtwork {
                        ArtworkMediaRow(
                            title: item.title,
                            subtitle: item.subtitle,
                            artwork: item.artworkURL,
                            index: index,
                            duration: item.durationSec,
                            isDownloaded: isDownloaded,
                            isPlaying: isPlaying
                        )
                    } else {
                        MediaRow(
                            title: item.title,
                            subtitle: item.subtitle,
                            index: index,
                            duration: item.durationSec,
                            isDownloaded: isDownloaded,
                            isPlaying: isPlaying,
                            offlineLabel: StationMessages.main("library.filterDownloaded")
                        )
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            RowOverflowMenu(itemTitle: item.title, content: menuContent)
        }
        .contextMenu { menuContent() }
    }
}
