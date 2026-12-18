import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

/// The result categories as a row of chips, as on the web.
struct MusicSearchCategoryPicker: View {
    @Binding var selection: MusicSearchCategory

    var body: some View {
        ChipGroup(
            label: StationMessages.native("nav.search"),
            options: MusicSearchCategory.allCases.map {
                ChipOption(value: $0, label: StationMessages.main($0.labelKey))
            },
            selection: $selection,
            axis: .horizontal
        )
    }
}
