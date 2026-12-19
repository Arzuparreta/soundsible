import SwiftUI

/// Holds a screen model for the life of a view, created the first time the
/// view's body runs.
///
/// `@State private var model = Model()` builds a model every time the view is
/// initialised, which SwiftUI does for each parent update and for navigation
/// destinations it only inspects, and frees all but one of them at once. The
/// box is trivial to build and free; the model is made once, for the view that
/// is actually shown.
nonisolated final class ScreenModelBox<Model: AnyObject>: @unchecked Sendable {
    private var model: Model?

    @MainActor
    func resolve(_ make: () -> Model) -> Model {
        if let model { return model }
        let made = make()
        model = made
        return made
    }
}

struct ScreenHost<Model: AnyObject, Content: View>: View {
    @State private var box = ScreenModelBox<Model>()
    private let make: () -> Model
    private let content: (Model) -> Content

    init(make: @escaping () -> Model, @ViewBuilder content: @escaping (Model) -> Content) {
        self.make = make
        self.content = content
    }

    var body: some View {
        content(box.resolve(make))
    }
}
