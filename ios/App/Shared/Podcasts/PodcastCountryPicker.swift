import SoundsibleContract
import SoundsibleCore
import SwiftUI

struct PodcastCountryPicker: View {
    let countries: [String]
    @Binding var country: String
    @Environment(\.locale) private var locale

    var body: some View {
        let options = countries.map { code in
            (code: code, name: locale.localizedString(forRegionCode: code.uppercased()) ?? code.uppercased())
        }.sorted { $0.name.compare($1.name, locale: locale) == .orderedAscending }
        Picker(StationMessages.shell("podcasts.country"), selection: $country) {
            ForEach(options, id: \.code) { option in
                Text(option.name).tag(option.code)
            }
        }
    }
}
