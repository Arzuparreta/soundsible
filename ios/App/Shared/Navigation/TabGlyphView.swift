import SoundsibleDesign
import SwiftUI

/// A destination's glyph in a tab or sidebar label: the web's product icon as a
/// template image, or an SF Symbol where the web has no icon.
struct TabGlyphView: View {
    let glyph: TabGlyph

    var body: some View {
        switch glyph {
        case let .product(icon):
            Image(soundsibleIcon: icon)
                .renderingMode(.template)
        case let .system(name):
            Image(systemName: name)
        }
    }
}
