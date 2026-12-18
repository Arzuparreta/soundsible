import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct ExpandedShelfView<BottomInset: View>: View {
    let page: Page?
    let shelf: PageRenderer.ExpandedShelf
    @Bindable var interactions: PageInteractionController
    var isDiscover: Bool = false
    var onFeedback: ((CommandVerb, Ref) -> Void)? = nil
    var feedbackBusy: Bool = false
    @ViewBuilder var bottomInset: () -> BottomInset

    var body: some View {
        ScrollView {
            if let page, let expanded = page.expanded(sectionID: shelf.id) {
                PageRenderer(
                    page: expanded,
                    interactions: interactions,
                    isSectionExpanded: { _ in true },
                    isDiscover: isDiscover,
                    onFeedback: onFeedback,
                    feedbackBusy: feedbackBusy
                )
            } else {
                ContentUnavailableView(
                    StationMessages.main("searchHome.sectionEmpty"),
                    systemImage: "music.note.list"
                )
            }
        }
        .navigationTitle(shelf.title)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { bottomInset() }
        .pageInteractions(interactions)
    }
}

extension ExpandedShelfView where BottomInset == EmptyView {
    init(
        page: Page?,
        shelf: PageRenderer.ExpandedShelf,
        interactions: PageInteractionController
    ) {
        self.init(page: page, shelf: shelf, interactions: interactions, bottomInset: { EmptyView() })
    }
}
