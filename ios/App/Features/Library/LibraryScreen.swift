import SwiftUI

/// The Library tab (the hub) or one collection pushed from anywhere.
struct LibraryScreen: View {
    @State private var model: LibraryModel

    init(model: LibraryModel) {
        _model = State(initialValue: model)
    }

    var body: some View {
        if model.isTabRoot {
            LibraryHubView(model: model)
        } else {
            LibraryCollectionView(model: model)
        }
    }
}
