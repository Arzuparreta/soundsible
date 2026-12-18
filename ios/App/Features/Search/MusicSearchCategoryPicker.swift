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
