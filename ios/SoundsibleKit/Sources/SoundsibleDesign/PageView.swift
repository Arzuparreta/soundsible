#if canImport(SwiftUI)
import SoundsibleContract
import SwiftUI

public extension EnvironmentValues {
    @Entry var loadsRailArtworkOnVisibility = false
}

/// Displays the engine's sections in their supplied order. The app supplies
/// the card and header controls that it supports.
public struct PageView<CardContent: View, HeaderActions: View, ImageContent: View>: View {
    private struct CardPosition: Identifiable {
        struct ID: Hashable {
            let ref: Ref
            let occurrence: Int
        }

        let id: ID
        let index: Int
    }

    private let page: Page
    private let message: (Message) -> String
    private let sectionAction: ((PageSection) -> AnyView?)?
    private let isSectionExpanded: ((PageSection) -> Bool)?
    private let headerKind: String?
    private let accentSeed: SRGBColor?
    private let moreLabel: String
    private let lessLabel: String
    private let artwork: (MediaPath?) -> ImageContent
    private let content: (PageSection, Int, Bool) -> CardContent
    private let headerActions: (PageHeader) -> HeaderActions
    private let design = DesignAppearance()

    public init(
        page: Page,
        message: @escaping (Message) -> String,
        sectionAction: ((PageSection) -> AnyView?)? = nil,
        isSectionExpanded: ((PageSection) -> Bool)? = nil,
        headerKind: String? = nil,
        accentSeed: SRGBColor? = nil,
        moreLabel: String = "",
        lessLabel: String = "",
        @ViewBuilder artwork: @escaping (MediaPath?) -> ImageContent,
        @ViewBuilder content: @escaping (PageSection, Int, Bool) -> CardContent,
        @ViewBuilder headerActions: @escaping (PageHeader) -> HeaderActions
    ) {
        self.page = page
        self.message = message
        self.sectionAction = sectionAction
        self.isSectionExpanded = isSectionExpanded
        self.headerKind = headerKind
        self.accentSeed = accentSeed
        self.moreLabel = moreLabel
        self.lessLabel = lessLabel
        self.artwork = artwork
        self.content = content
        self.headerActions = headerActions
    }

    public var body: some View {
        LazyVStack(alignment: .leading, spacing: design.density.spaceXl) {
            if let header = page.header {
                let isRound = page.kind == .artist || page.kind == .catalogArtist
                EntityHero(
                    kind: headerKind,
                    title: header.title,
                    subtitle: header.subtitle,
                    meta: header.date.map { [$0] } ?? [],
                    description: header.description,
                    isRoundArtwork: isRound,
                    accentSeed: accentSeed,
                    moreLabel: moreLabel,
                    lessLabel: lessLabel
                ) {
                    artwork(header.artwork)
                } actions: {
                    headerActions(header)
                }
            }

            ForEach(page.sections.filter { !$0.cards.isEmpty }, id: \.id) { section in
                let title = section.title.map(message)
                let note = section.note.map(message)
                let action = sectionAction?(section)
                SectionView(title: title, note: note) {
                    if let action { action }
                } content: {
                    cards(section)
                }
            }
        }
        .padding(.horizontal, design.density.gutter)
    }

    @ViewBuilder
    private func cards(_ section: PageSection) -> some View {
        let positions = cardPositions(section.cards)
        switch section.layout {
        case .rail:
            Rail(positions, id: \.id, expanded: isSectionExpanded?(section) ?? false) { position in
                content(section, position.index, true)
            }
        case .grid, .gridRound:
            LazyVGrid(
                columns: [
                    GridItem(
                        .adaptive(minimum: max(120, design.density.browseCardMin * 0.85)),
                        spacing: design.density.browseCardGap,
                        alignment: .topLeading
                    ),
                ],
                alignment: .leading,
                spacing: design.density.browseCardGap
            ) {
                ForEach(positions) { position in
                    content(section, position.index, true)
                }
            }
        case .hero:
            VStack(alignment: .leading, spacing: design.density.spaceMd) {
                ForEach(positions) { position in
                    content(section, position.index, false)
                        .padding(design.density.spaceMd)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            design.palette.bgRaised.swiftUIColor,
                            in: .rect(cornerRadius: DesignTokens.radiusMd)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: DesignTokens.radiusMd)
                                .stroke(design.palette.hairline.swiftUIColor, lineWidth: 1)
                        }
                }
            }
        case .rows, .unknown:
            LazyVStack(alignment: .leading, spacing: design.density.spaceSm) {
                ForEach(positions) { position in
                    content(section, position.index, false)
                }
            }
        }
    }

    private func cardPositions(_ cards: [Card]) -> [CardPosition] {
        var occurrences: [Ref: Int] = [:]
        return cards.enumerated().map { index, card in
            let occurrence = occurrences[card.ref, default: 0]
            occurrences[card.ref] = occurrence + 1
            return CardPosition(id: .init(ref: card.ref, occurrence: occurrence), index: index)
        }
    }
}
#endif
