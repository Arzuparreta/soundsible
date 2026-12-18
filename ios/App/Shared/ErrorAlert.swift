import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

extension Binding where Value == Bool {
    static func isPresent<T>(_ value: Binding<T?>) -> Binding<Bool> {
        Binding<Bool>(
            get: { value.wrappedValue != nil },
            set: { if !$0 { value.wrappedValue = nil } }
        )
    }
}

extension View {
    func errorAlert(
        title: String = StationMessages.shell("common.loadFailed"),
        message: Binding<String?>
    ) -> some View {
        alert(title, isPresented: .isPresent(message)) {
            Button(StationMessages.native("common.ok"), role: .cancel) {}
        } message: {
            Text(message.wrappedValue ?? "")
        }
    }
}
