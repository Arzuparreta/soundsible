import SoundsibleContract
import SoundsibleCore
import SwiftUI

struct MusicSearchCategoryPicker: View {
    @Binding var selection: MusicSearchCategory

    var body: some View {
        Picker(StationMessages.native("nav.search"), selection: $selection) {
            ForEach(MusicSearchCategory.allCases, id: \.self) { category in
                Text(StationMessages.main(category.labelKey)).tag(category)
            }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal)
    }
}

struct MusicSearchSectionAction: View {
    let section: PageSection
    @Binding var selection: MusicSearchCategory

    var body: some View {
        if selection == .all,
           let category = MusicSearchCategory.allCases.first(where: { $0 != .all && $0.sectionID == section.id }),
           category == .songs ? (section.total ?? 0) > section.cards.count : section.cards.count > 2 {
            Button(label(for: category)) { selection = category }
                .font(.subheadline)
                .accessibilityLabel(category == .songs ? label(for: category)
                    : "\(label(for: category)) \(StationMessages.main(category.labelKey))")
        }
    }

    private func label(for category: MusicSearchCategory) -> String {
        if category == .songs, let total = section.total {
            return StationMessages.text(Message(
                catalogue: "main", key: "search.seeAllSongs", params: ["count": String(total)]
            ))
        }
        return StationMessages.shell("searchHome.seeAll")
    }
}
