import SoundsibleContract
import SoundsibleDesign
import SwiftUI
import UIKit

struct MediaArtwork: View {
    let path: MediaPath?
    @Environment(PlayerModel.self) private var player
    @State private var loaded: (path: MediaPath, image: UIImage)?
    private let design = DesignAppearance()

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
            .task(id: path) {
                guard let path, let image = await player.contentArtwork(path), !Task.isCancelled else { return }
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
