#if canImport(SwiftUI)
import SwiftUI

public extension EnvironmentValues {
    @Entry var loadsRailArtworkOnVisibility = false
}

public struct BrowseGrid<Data: RandomAccessCollection, ID: Hashable, CardContent: View>: View {
    private let data: Data
    private let id: KeyPath<Data.Element, ID>
    private let card: (Data.Element) -> CardContent
    private let design = DesignAppearance()

    public init(
        _ data: Data,
        id: KeyPath<Data.Element, ID>,
        @ViewBuilder card: @escaping (Data.Element) -> CardContent
    ) {
        self.data = data
        self.id = id
        self.card = card
    }

    public var body: some View {
        LazyVGrid(
            columns: [
                GridItem(
                    .adaptive(minimum: max(120, design.density.browseCardMin * 0.85)),
                    spacing: design.density.browseCardGap,
                    alignment: .topLeading
                ),
            ],
            alignment: .leading,
            spacing: design.density.spaceXl
        ) {
            ForEach(data, id: id) { element in
                card(element)
            }
        }
    }
}

public struct Rail<Data: RandomAccessCollection, ID: Hashable, CardContent: View>: View {
    private let data: Data
    private let id: KeyPath<Data.Element, ID>
    private let expanded: Bool
    private let card: (Data.Element) -> CardContent
    private let design = DesignAppearance()

    public init(
        _ data: Data,
        id: KeyPath<Data.Element, ID>,
        expanded: Bool = false,
        @ViewBuilder card: @escaping (Data.Element) -> CardContent
    ) {
        self.data = data
        self.id = id
        self.expanded = expanded
        self.card = card
    }

    public var body: some View {
        if expanded {
            BrowseGrid(data, id: id, card: card)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: design.density.browseCardGap) {
                    ForEach(data, id: id) { element in
                        card(element)
                            .frame(width: design.density.browseCardMin)
                    }
                }
                .scrollTargetLayout()
                .environment(\.loadsRailArtworkOnVisibility, true)
            }
            .scrollTargetBehavior(.viewAligned)
            .scrollClipDisabled()
        }
    }
}
#endif
