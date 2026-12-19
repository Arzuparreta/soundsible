import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct MusicSearchSectionAction: View {
    let section: PageSection
    @Binding var selection: MusicSearchCategory
    private let design = DesignAppearance()

    var body: some View {
        if selection == .all,
           let category = MusicSearchCategory.allCases.first(where: { $0 != .all && $0.sectionID == section.id }),
           category == .songs ? (section.total ?? 0) > section.cards.count : section.cards.count > 2 {
            Button(label(for: category)) { selection = category }
                .font(design.font(.label, weight: .semibold))
                .foregroundStyle(design.resolvedAccentInk.swiftUIColor)
                .accessibilityLabel(category == .songs ? label(for: category)
                    : "\(label(for: category)) \(StationMessages.main(category.labelKey))")
        }
    }

    private func label(for category: MusicSearchCategory) -> String {
        if category == .songs, let total = section.total {
            return StationMessages.main("search.seeAllSongs", params: ["count": String(total)])
        }
        return StationMessages.shell("searchHome.seeAll")
    }
}
