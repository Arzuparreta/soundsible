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
    private let content: (PageSection, Int, Bool) -> CardContent
    private let headerActions: (PageHeader) -> HeaderActions
    private let artwork: (MediaPath?) -> ImageContent
    private let sectionAction: ((PageSection) -> AnyView?)?
    private let design = DesignAppearance()

    public init(
        page: Page,
        message: @escaping (Message) -> String,
        sectionAction: ((PageSection) -> AnyView?)? = nil,
        @ViewBuilder artwork: @escaping (MediaPath?) -> ImageContent,
        @ViewBuilder content: @escaping (PageSection, Int, Bool) -> CardContent,
        @ViewBuilder headerActions: @escaping (PageHeader) -> HeaderActions
    ) {
        self.page = page
        self.message = message
        self.sectionAction = sectionAction
        self.artwork = artwork
        self.content = content
        self.headerActions = headerActions
    }

    public var body: some View {
        LazyVStack(alignment: .leading, spacing: design.density.spaceXl) {
            if let header = page.header {
                VStack(alignment: .leading, spacing: design.density.spaceSm) {
                    if let image = header.artwork {
                        artwork(image)
                            .frame(width: 128, height: 128)
                            .clipShape(.rect(cornerRadius: DesignTokens.radiusMd))
                    }
                    Text(header.title).font(.title2.bold())
                    if let subtitle = header.subtitle {
                        Text(subtitle).foregroundStyle(.secondary)
                    }
                    if let description = header.description {
                        Text(description).foregroundStyle(.secondary)
                    }
                    headerActions(header)
                }
            }
            ForEach(page.sections.filter { !$0.cards.isEmpty }, id: \.id) { section in
                let title = section.title.map(message) ?? ""
                let action = sectionAction?(section)
                VStack(alignment: .leading, spacing: design.density.spaceSm) {
                    if !title.isEmpty || action != nil {
                        HStack {
                            if !title.isEmpty {
                                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                            }
                            if let action {
                                Spacer()
                                action
                            }
                        }
                    }
                    if let note = section.note.map(message), !note.isEmpty {
                        Text(note).font(.caption).foregroundStyle(.secondary)
                    }
                    cards(section)
                }
            }
        }
        .padding(.horizontal)
    }

    @ViewBuilder
    private func cards(_ section: PageSection) -> some View {
        let positions = cardPositions(section.cards)
        switch section.layout {
        case .rail:
            ScrollView(.horizontal) {
                // Measure the tallest card, including text on cards beyond
                // the leading edge. Artwork still loads on demand.
                HStack(alignment: .top, spacing: design.density.spaceMd) {
                    ForEach(positions) { position in
                        content(section, position.index, true).frame(width: 144)
                    }
                }
                .environment(\.loadsRailArtworkOnVisibility, true)
            }
        case .grid, .gridRound:
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 120), alignment: .topLeading)],
                alignment: .leading,
                spacing: design.density.spaceMd
            ) {
                ForEach(positions) { position in
                    content(section, position.index, true)
                }
            }
        case .hero, .rows, .unknown:
            LazyVStack(alignment: .leading, spacing: design.density.spaceMd) {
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
