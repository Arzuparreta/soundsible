#if canImport(SwiftUI)
import SwiftUI

public struct MediaCard<Artwork: View>: View {
    private let title: String
    private let subtitle: String?
    private let round: Bool
    private let note: String?
    private let detail: String?
    private let badge: String?
    private let artwork: Artwork
    private let design = DesignAppearance()

    public init(
        title: String, subtitle: String?, round: Bool = false, note: String? = nil,
        detail: String? = nil, badge: String? = nil, @ViewBuilder artwork: () -> Artwork
    ) {
        self.title = title
        self.subtitle = subtitle
        self.round = round
        self.note = note
        self.detail = detail
        self.badge = badge
        self.artwork = artwork()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: design.density.spaceXs) {
            artwork
                .aspectRatio(1, contentMode: .fit)
                .clipShape(.rect(cornerRadius: round ? DesignTokens.radiusFull : DesignTokens.radiusSm))
                .overlay(alignment: .topLeading) {
                    if let badge {
                        Text(badge).font(.caption2.weight(.semibold))
                            .padding(6)
                            .background(.regularMaterial, in: Capsule())
                            .padding(6)
                    }
                }
            Text(title).font(.subheadline.weight(.medium)).lineLimit(2)
            if let subtitle {
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            if let detail {
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            if let note, !note.isEmpty {
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
        }
        // The column width determines the square artwork. Let the card grow
        // vertically when its title wraps or it has additional metadata.
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}
#endif
