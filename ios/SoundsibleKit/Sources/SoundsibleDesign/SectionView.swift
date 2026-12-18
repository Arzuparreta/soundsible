#if canImport(SwiftUI)
import SwiftUI

public struct SectionView<ActionContent: View, Content: View>: View {
    private let title: String?
    private let note: String?
    private let action: ActionContent
    private let content: Content
    private let design = DesignAppearance()

    public init(
        title: String? = nil,
        note: String? = nil,
        @ViewBuilder action: () -> ActionContent,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.note = note
        self.action = action()
        self.content = content()
    }

    public var body: some View {
        let hasTitle = title?.isEmpty == false
        let hasAction = ActionContent.self != EmptyView.self
        let hasNote = note?.isEmpty == false
        VStack(alignment: .leading, spacing: design.density.spaceMd) {
            if hasTitle || hasAction || hasNote {
                VStack(alignment: .leading, spacing: design.density.space2xs) {
                    if hasTitle || hasAction {
                        HStack(alignment: .firstTextBaseline, spacing: design.density.spaceSm) {
                            if let title, !title.isEmpty {
                                Text(title)
                                    .font(design.font(.h2))
                                    .foregroundStyle(design.palette.inkPrimary.swiftUIColor)
                                    .accessibilityAddTraits(.isHeader)
                            }
                            Spacer(minLength: 0)
                            action
                        }
                    }
                    if let note, !note.isEmpty {
                        Text(note)
                            .font(design.font(.caption))
                            .foregroundStyle(design.palette.inkSecondary.swiftUIColor)
                    }
                }
            }
            content
        }
    }
}

public extension SectionView where ActionContent == EmptyView {
    init(
        title: String? = nil,
        note: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.init(title: title, note: note, action: { EmptyView() }, content: content)
    }
}
#endif
