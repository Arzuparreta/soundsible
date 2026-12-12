import SoundsibleContract
import SoundsibleDesign
import SwiftUI
import UIKit

struct MediaArtwork: View {
    let path: MediaPath?
    @Environment(PlayerModel.self) private var player
    @Environment(\.loadsRailArtworkOnVisibility) private var loadsOnVisibility
    @State private var loaded: (path: MediaPath, image: UIImage)?
    @State private var hasBeenVisible = false
    private let design = DesignAppearance()

    private var requestPath: MediaPath? {
        loadsOnVisibility && !hasBeenVisible ? nil : path
    }

    var body: some View {
        Rectangle()
            .fill(design.palette.bgRaised.swiftUIColor)
            .overlay {
                if let loaded, loaded.path == path {
                    Image(uiImage: loaded.image).resizable().scaledToFill()
                } else {
                    Image(systemName: "music.note").foregroundStyle(.secondary)
                }
            }
            .clipped()
            .accessibilityHidden(true)
            .onScrollVisibilityChange(threshold: 0.1) { visible in
                if loadsOnVisibility && visible { hasBeenVisible = true }
            }
            .task(id: requestPath) { [requestPath] in
                guard let path = requestPath,
                      let image = await player.contentArtwork(path), !Task.isCancelled else { return }
                loaded = (path, image)
            }
    }
}

struct ArtworkMediaRow: View {
    let title: String
    let subtitle: String
    let artwork: MediaPath?
    let duration: Int?
    let isDownloaded: Bool

    var body: some View {
        HStack(spacing: 12) {
            MediaArtwork(path: artwork)
                .frame(width: 40, height: 40)
                .clipShape(.rect(cornerRadius: DesignTokens.radiusSm))
            MediaRow(title: title, subtitle: subtitle, duration: duration, isDownloaded: isDownloaded)
        }
        .contentShape(Rectangle())
    }
}
