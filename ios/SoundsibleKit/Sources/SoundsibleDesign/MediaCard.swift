#if canImport(SwiftUI)
import SwiftUI

public struct MediaCard<Artwork: View>: View {
    private let title: String
    private let subtitle: String?
    private let round: Bool
    private let note: String?
    private let detail: String?
    private let badge: String?
    private let isPlaying: Bool
    private let artwork: Artwork
    private let design = DesignAppearance()

    public init(
        title: String,
        subtitle: String?,
        round: Bool = false,
        note: String? = nil,
        detail: String? = nil,
        badge: String? = nil,
        isPlaying: Bool = false,
        @ViewBuilder artwork: () -> Artwork
    ) {
        self.title = title
        self.subtitle = subtitle
        self.round = round
        self.note = note
        self.detail = detail
        self.badge = badge
        self.isPlaying = isPlaying
        self.artwork = artwork()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: design.density.spaceXs) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    artwork
                }
                .clipShape(.rect(cornerRadius: round ? DesignTokens.radiusFull : DesignTokens.radiusSm))
                .overlay {
                    if isPlaying {
                        RoundedRectangle(cornerRadius: round ? DesignTokens.radiusFull : DesignTokens.radiusSm)
                            .stroke(design.resolvedAccent.swiftUIColor, lineWidth: 2)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if let badge {
                        StatusTag(badge, tone: .neutral)
                            .padding(6)
                    }
                }
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(isPlaying ? design.resolvedAccentInk.swiftUIColor : design.palette.inkPrimary.swiftUIColor)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(design.palette.inkSecondary.swiftUIColor)
                    .lineLimit(1)
            }
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(design.palette.inkTertiary.swiftUIColor)
                    .multilineTextAlignment(.leading)
            }
            if let note, !note.isEmpty {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(design.palette.inkTertiary.swiftUIColor)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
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
