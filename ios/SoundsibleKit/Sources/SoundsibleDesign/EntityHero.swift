#if canImport(SwiftUI)
import SwiftUI

public struct EntityHero<Artwork: View, Actions: View, Accessory: View>: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var descriptionExpanded = false

    private let kind: String?
    private let title: String
    private let subtitle: String?
    private let meta: [String]
    private let description: String?
    private let isRoundArtwork: Bool
    private let accentSeed: SRGBColor?
    private let moreLabel: String
    private let lessLabel: String
    private let artwork: Artwork
    private let actions: Actions
    private let accessory: Accessory
    private let design = DesignAppearance()

    public init(
        kind: String? = nil,
        title: String,
        subtitle: String? = nil,
        meta: [String] = [],
        description: String? = nil,
        isRoundArtwork: Bool = false,
        accentSeed: SRGBColor? = nil,
        moreLabel: String = "",
        lessLabel: String = "",
        @ViewBuilder artwork: () -> Artwork,
        @ViewBuilder actions: () -> Actions,
        @ViewBuilder accessory: () -> Accessory
    ) {
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.meta = meta.filter { !$0.isEmpty }
        self.description = description
        self.isRoundArtwork = isRoundArtwork
        self.accentSeed = accentSeed
        self.moreLabel = moreLabel
        self.lessLabel = lessLabel
        self.artwork = artwork()
        self.actions = actions()
        self.accessory = accessory()
    }

    private var artworkFrameSize: CGFloat {
        EntityHeroMetrics.artworkSize(isRegular: sizeClass == .regular)
    }

    private var artworkCornerRadius: CGFloat {
        isRoundArtwork ? DesignTokens.radiusFull : DesignTokens.radiusMd
    }

    public var body: some View {
        let washSeed = accentSeed ?? design.artworkSeed
        ZStack(alignment: .topLeading) {
            if washSeed != nil {
                CoverGradient(washAccent: washSeed)
                    .mask(
                        LinearGradient(
                            colors: [.white, .white.opacity(0.45), .clear],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
            }

            Group {
                if sizeClass == .regular {
                    HStack(alignment: .bottom, spacing: design.density.spaceLg) {
                        artworkView
                        detailsColumn
                        Spacer(minLength: 0)
                    }
                } else {
                    VStack(alignment: .leading, spacing: design.density.spaceMd) {
                        artworkView
                        detailsColumn
                    }
                }
            }
            .padding(.top, design.density.spaceSm)
            .padding(.bottom, design.density.spaceMd)
        }
    }

    private var artworkView: some View {
        Color.clear
            .frame(width: artworkFrameSize, height: artworkFrameSize)
            .overlay {
                artwork
            }
            .clipShape(.rect(cornerRadius: artworkCornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: artworkCornerRadius)
                    .stroke(design.palette.hairlineSoft.swiftUIColor, lineWidth: 1)
            }
    }

    private var detailsColumn: some View {
        VStack(alignment: .leading, spacing: design.density.spaceXs) {
            if let kind, !kind.isEmpty {
                Text(kind.uppercased())
                    .font(design.font(.caption, weight: .semibold))
                    .foregroundStyle(design.palette.inkTertiary.swiftUIColor)
                    .tracking(0.6)
            }

            Text(title)
                .font(design.font(.h1))
                .foregroundStyle(design.palette.inkPrimary.swiftUIColor)
                .accessibilityAddTraits(.isHeader)

            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(design.font(.body, weight: .medium))
                    .foregroundStyle(design.palette.inkSecondary.swiftUIColor)
            }

            if !meta.isEmpty {
                Text(meta.joined(separator: " · "))
                    .font(design.font(.caption))
                    .foregroundStyle(design.palette.inkTertiary.swiftUIColor)
            }

            if let description, !description.isEmpty {
                VStack(alignment: .leading, spacing: design.density.space2xs) {
                    Text(description)
                        .font(design.font(.label))
                        .foregroundStyle(design.palette.inkSecondary.swiftUIColor)
                        .lineLimit(descriptionExpanded ? nil : 3)
                    if !moreLabel.isEmpty, !lessLabel.isEmpty, description.count > 120 {
                        Button(descriptionExpanded ? lessLabel : moreLabel) {
                            withAnimation(design.effectiveReduceMotion ? nil : .easeInOut(duration: DesignTokens.durShort / 1000)) {
                                descriptionExpanded.toggle()
                            }
                        }
                        .font(design.font(.label, weight: .semibold))
                        .foregroundStyle(design.resolvedAccentInk.swiftUIColor)
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, design.density.space2xs)
            }

            ActionBar {
                actions
                accessory
            }
            .padding(.top, design.density.spaceSm)
        }
    }
}

public extension EntityHero where Accessory == EmptyView {
    init(
        kind: String? = nil,
        title: String,
        subtitle: String? = nil,
        meta: [String] = [],
        description: String? = nil,
        isRoundArtwork: Bool = false,
        accentSeed: SRGBColor? = nil,
        moreLabel: String = "",
        lessLabel: String = "",
        @ViewBuilder artwork: () -> Artwork,
        @ViewBuilder actions: () -> Actions
    ) {
        self.init(
            kind: kind,
            title: title,
            subtitle: subtitle,
            meta: meta,
            description: description,
            isRoundArtwork: isRoundArtwork,
            accentSeed: accentSeed,
            moreLabel: moreLabel,
            lessLabel: lessLabel,
            artwork: artwork,
            actions: actions,
            accessory: { EmptyView() }
        )
    }
}
#endif
