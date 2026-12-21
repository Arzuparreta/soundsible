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
    var isSelecting: Bool = false
    var isSelected: Bool = false
    let onTap: () -> Void
    @ViewBuilder var menuContent: () -> MenuContent
    private let design = DesignAppearance()

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onTap) {
                HStack(spacing: design.density.spaceSm) {
                    if isSelecting {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 22))
                            .foregroundStyle(isSelected
                                ? design.resolvedAccentInk.swiftUIColor
                                : design.palette.inkTertiary.swiftUIColor)
                            .frame(width: 28, height: 28)
                            .accessibilityHidden(true)
                    }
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
            .accessibilityAddTraits(isSelecting && isSelected ? .isSelected : [])

            if !isSelecting {
                RowOverflowMenu(itemTitle: item.title, content: menuContent)
            }
        }
        .contextMenu {
            if !isSelecting {
                menuContent()
            }
        }
    }
}
