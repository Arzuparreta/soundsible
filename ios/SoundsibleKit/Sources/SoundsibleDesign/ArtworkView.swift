#if canImport(SwiftUI)
import SwiftUI

/// How large an image the loader should produce for a surface.
public enum ArtworkSize: String, Sendable {
    case thumbnail
    case card
    case hero
}

/// What `ArtworkView` needs from the app. The app owns fetching, decoding and
/// caching; the design package only asks for an image by key.
@MainActor
public protocol ArtworkPipeline: Sendable {
    /// An already-decoded image, so a recycled row never flashes a placeholder.
    func cachedImage(for key: String, size: ArtworkSize) -> Image?
    /// Loads (or fetches) the image. `nil` when there is none.
    func image(for key: String, size: ArtworkSize) async -> Image?
}

public extension EnvironmentValues {
    @Entry var artworkPipeline: (any ArtworkPipeline)? = nil
}

/// Square cover art that fills its frame. Without a pipeline or an image it
/// shows the seeded gradient, so lists keep their geometry while loading.
public struct ArtworkView: View {
    private let key: String?
    private let size: ArtworkSize
    private let seed: String?
    private let round: Bool
    private let radius: Double
    @Environment(\.artworkPipeline) private var pipeline
    @Environment(\.loadsRailArtworkOnVisibility) private var loadsOnVisibility
    @State private var loadedKey: String?
    @State private var loadedImage: Image?
    @State private var hasBeenVisible = false

    public init(
        key: String?,
        size: ArtworkSize = .card,
        seed: String? = nil,
        round: Bool = false,
        cornerRadius: Double = DesignTokens.radiusSm
    ) {
        self.key = key
        self.size = size
        self.seed = seed
        self.round = round
        self.radius = cornerRadius
    }

    private var requestKey: String? {
        loadsOnVisibility && !hasBeenVisible ? nil : key
    }

    public var body: some View {
        let image = (loadedKey == key ? loadedImage : nil) ?? key.flatMap { pipeline?.cachedImage(for: $0, size: size) }
        Color.clear
            .overlay {
                if let image {
                    image.resizable().scaledToFill()
                } else {
                    CoverGradient(seed: seed ?? key ?? "soundsible")
                        .overlay {
                            IconView(.album, size: 20)
                                .foregroundStyle(.white.opacity(0.65))
                        }
                }
            }
            .clipShape(.rect(cornerRadius: round ? DesignTokens.radiusFull : radius))
            .accessibilityHidden(true)
            .onScrollVisibilityChange(threshold: 0.1) { visible in
                if loadsOnVisibility && visible { hasBeenVisible = true }
            }
            .task(id: requestKey) { [requestKey] in
                guard let requestKey, let pipeline else { return }
                if loadedKey == requestKey { return }
                if let cached = pipeline.cachedImage(for: requestKey, size: size) {
                    loadedKey = requestKey
                    loadedImage = cached
                    return
                }
                guard let image = await pipeline.image(for: requestKey, size: size), !Task.isCancelled else { return }
                loadedKey = requestKey
                loadedImage = image
            }
    }
}
#endif
