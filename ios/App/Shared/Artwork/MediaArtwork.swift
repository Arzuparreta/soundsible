import SoundsibleContract
import SoundsibleDesign
import SwiftUI
import UIKit

struct MediaArtwork: View {
    let path: MediaPath?
    var tier: ArtworkTier = .card
    var seed: String? = nil

    @Environment(AppModel.self) private var app: AppModel?
    @Environment(\.artworkDecodeBudget) private var budget
    @Environment(\.loadsRailArtworkOnVisibility) private var loadsOnVisibility
    @State private var loaded: (path: MediaPath, image: UIImage)?
    @State private var hasBeenVisible = false

    private var requestPath: MediaPath? {
        loadsOnVisibility && !hasBeenVisible ? nil : path
    }

    var body: some View {
        let displayImage = (loaded?.path == path ? loaded?.image : nil)
            ?? path.flatMap { app?.artworkService?.cachedImage(for: $0, tier: tier) }
        Color.clear
            .overlay {
                if let image = displayImage {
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
            .onScrollVisibilityChange(threshold: 0.01) { visible in
                if loadsOnVisibility && visible { hasBeenVisible = true }
            }
            .task(id: requestPath) { [requestPath] in
                guard let path = requestPath,
                      let service = app?.artworkService else { return }
                if loaded?.path == path { return }
                if let cached = service.cachedImage(for: path, tier: tier) {
                    loaded = (path, cached)
                    return
                }
                guard !Task.isCancelled,
                      let image = await service.image(for: path, tier: tier, budget: budget),
                      !Task.isCancelled else { return }
                loaded = (path, image)
            }
    }
}

struct ArtworkMediaRow<Trailing: View>: View {
    let title: String
    let subtitle: String
    var annotation: String? = nil
    let artwork: MediaPath?
    var artworkSize: CGFloat? = nil
    var isRound: Bool = false
    var index: Int? = nil
    var duration: Int? = nil
    var isDownloaded: Bool = false
    var isPlaying: Bool = false
    var isDimmed: Bool = false
    @ViewBuilder var trailing: () -> Trailing
    private let design = DesignAppearance()

    var body: some View {
        let side = artworkSize ?? design.density.coverSm
        let radius = isRound ? DesignTokens.radiusFull : DesignTokens.radiusSm
        MediaRow(
            title: title,
            subtitle: subtitle,
            annotation: annotation,
            index: index,
            duration: duration,
            isDownloaded: isDownloaded,
            isPlaying: isPlaying,
            isDimmed: isDimmed,
            offlineLabel: StationMessages.main("library.filterDownloaded")
        ) {
            MediaArtwork(path: artwork, tier: .thumbnail, seed: title)
                .frame(width: side, height: side)
                .clipShape(.rect(cornerRadius: radius))
                .overlay {
                    RoundedRectangle(cornerRadius: radius)
                        .stroke(design.palette.hairlineSoft.swiftUIColor, lineWidth: 1)
                }
        } trailing: {
            trailing()
        }
    }
}

extension ArtworkMediaRow where Trailing == EmptyView {
    init(
        title: String,
        subtitle: String,
        annotation: String? = nil,
        artwork: MediaPath?,
        artworkSize: CGFloat? = nil,
        isRound: Bool = false,
        index: Int? = nil,
        duration: Int? = nil,
        isDownloaded: Bool = false,
        isPlaying: Bool = false,
        isDimmed: Bool = false
    ) {
        self.init(
            title: title,
            subtitle: subtitle,
            annotation: annotation,
            artwork: artwork,
            artworkSize: artworkSize,
            isRound: isRound,
            index: index,
            duration: duration,
            isDownloaded: isDownloaded,
            isPlaying: isPlaying,
            isDimmed: isDimmed,
            trailing: { EmptyView() }
        )
    }
}
