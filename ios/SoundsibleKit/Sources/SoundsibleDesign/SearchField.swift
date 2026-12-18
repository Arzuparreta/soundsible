#if canImport(SwiftUI)
import SwiftUI

/// An in-content search field at `controlH`. Navigation-level search uses the
/// system `.searchable`; this is for fields that live inside a page.
public struct SearchField: View {
    @Binding private var text: String
    private let prompt: String
    private let clearLabel: String
    private let onSubmit: () -> Void
    @FocusState private var focused: Bool
    private let design = DesignAppearance()

    public init(text: Binding<String>, prompt: String, clearLabel: String, onSubmit: @escaping () -> Void = {}) {
        self._text = text
        self.prompt = prompt
        self.clearLabel = clearLabel
        self.onSubmit = onSubmit
    }

    public var body: some View {
        HStack(spacing: design.density.spaceSm) {
            IconView(.search, size: design.density.iconMd)
                .foregroundStyle(design.palette.inkTertiary.swiftUIColor)
            TextField("", text: $text, prompt: Text(prompt).foregroundStyle(design.palette.inkTertiary.swiftUIColor))
                .font(design.font(.body))
                .foregroundStyle(design.palette.inkPrimary.swiftUIColor)
                .focused($focused)
                .submitLabel(.search)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .onSubmit(onSubmit)
            if !text.isEmpty {
                Button {
                    text = ""
                    focused = true
                } label: {
                    IconView(.close, size: design.density.iconSm)
                        .foregroundStyle(design.palette.inkSecondary.swiftUIColor)
                        .frame(minWidth: design.density.controlH, minHeight: design.density.controlH)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(clearLabel)
            }
        }
        .padding(.leading, design.density.spaceMd)
        .frame(minHeight: design.density.controlH)
        .background(design.palette.bgElevated.swiftUIColor, in: Capsule())
        .overlay { Capsule().stroke(design.palette.hairline.swiftUIColor, lineWidth: 1) }
    }
}
#endif
