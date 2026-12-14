import SoundsibleContract
import SoundsibleDesign
import SwiftUI
import UIKit

struct MediaArtwork: View {
    let path: MediaPath?
    var tier: ArtworkTier = .card
    var seed: String? = nil

    @Environment(AppModel.self) private var app
    @Environment(\.loadsRailArtworkOnVisibility) private var loadsOnVisibility
    @State private var loaded: (path: MediaPath, image: UIImage)?
    @State private var hasBeenVisible = false

    private var requestPath: MediaPath? {
        loadsOnVisibility && !hasBeenVisible ? nil : path
    }

    var body: some View {
        let syncImage = path.flatMap { app.artworkService?.cachedImage(for: $0, tier: tier) }
        Color.clear
            .overlay {
                if let image = (loaded?.path == path ? loaded?.image : nil) ?? syncImage {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    CoverGradient(seed: seed ?? path ?? "soundsible")
                        .overlay {
                            Image(systemName: "music.note")
                                .foregroundStyle(.white.opacity(0.65))
                        }
                }
            }
            .clipped()
            .accessibilityHidden(true)
            .onScrollVisibilityChange(threshold: 0.1) { visible in
                if loadsOnVisibility && visible { hasBeenVisible = true }
            }
        .task(id: requestPath) { [requestPath] in
            guard let path = requestPath,
                  let service = app.artworkService else { return }
            if loaded?.path == path { return }
            if let cached = service.cachedImage(for: path, tier: tier) {
                loaded = (path, cached)
                return
            }
            guard let image = await service.image(for: path, tier: tier),
                  !Task.isCancelled else { return }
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
            MediaArtwork(path: artwork, tier: .thumbnail, seed: title)
                .frame(width: 44, height: 44)
                .clipShape(.rect(cornerRadius: DesignTokens.radiusSm))
            MediaRow(title: title, subtitle: subtitle, duration: duration, isDownloaded: isDownloaded)
        }
        .contentShape(Rectangle())
    }
}
