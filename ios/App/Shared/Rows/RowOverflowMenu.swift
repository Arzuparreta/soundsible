import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct RowOverflowMenu<Content: View>: View {
    let itemTitle: String
    @ViewBuilder var content: () -> Content
    private let design = DesignAppearance()

    var body: some View {
        Menu {
            content()
        } label: {
            IconView(.more, size: design.density.iconMd)
                .foregroundStyle(design.palette.inkTertiary.swiftUIColor)
                .frame(width: design.density.controlH, height: design.density.controlH)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("\(StationMessages.shell("common.more")): \(itemTitle)")
    }
}
