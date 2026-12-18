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
        let cornerRadius = round ? DesignTokens.radiusFull : DesignTokens.radiusMd
        VStack(alignment: .leading, spacing: design.density.spaceSm) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    artwork
                }
                .clipShape(.rect(cornerRadius: cornerRadius))
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .stroke(
                            isPlaying ? design.resolvedAccent.swiftUIColor : design.palette.hairlineSoft.swiftUIColor,
                            lineWidth: isPlaying ? DesignTokens.focusRingWidth : 1
                        )
                }
                .overlay(alignment: .topLeading) {
                    if let badge {
                        StatusTag(badge, tone: .accent, filled: true)
                            .padding(design.density.spaceXs)
                    }
                }
            VStack(alignment: .leading, spacing: design.density.space2xs) {
                Text(title)
                    .font(design.font(.label, weight: .semibold))
                    .foregroundStyle(isPlaying ? design.resolvedAccentInk.swiftUIColor : design.palette.inkPrimary.swiftUIColor)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(design.font(.caption))
                        .foregroundStyle(design.palette.inkSecondary.swiftUIColor)
                        .lineLimit(1)
                }
                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(design.font(.caption))
                        .foregroundStyle(design.palette.inkTertiary.swiftUIColor)
                        .lineLimit(1)
                        .multilineTextAlignment(.leading)
                }
                if let note, !note.isEmpty {
                    Text(note)
                        .font(design.font(.caption))
                        .foregroundStyle(design.palette.inkTertiary.swiftUIColor)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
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
