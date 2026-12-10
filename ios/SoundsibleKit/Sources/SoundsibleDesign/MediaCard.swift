#if canImport(SwiftUI)
import SwiftUI

public struct MediaCard<Artwork: View>: View {
    private let title: String
    private let subtitle: String?
    private let round: Bool
    private let artwork: Artwork
    private let design = DesignAppearance()

    public init(title: String, subtitle: String?, round: Bool = false, @ViewBuilder artwork: () -> Artwork) {
        self.title = title
        self.subtitle = subtitle
        self.round = round
        self.artwork = artwork()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: design.density.spaceXs) {
            artwork
                .aspectRatio(1, contentMode: .fit)
                .clipShape(.rect(cornerRadius: round ? DesignTokens.radiusFull : DesignTokens.radiusSm))
            Text(title).font(.subheadline.weight(.medium)).lineLimit(2)
            if let subtitle {
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}
#endif
