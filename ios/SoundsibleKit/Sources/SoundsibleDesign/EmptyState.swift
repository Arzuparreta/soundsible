#if canImport(SwiftUI)
import SwiftUI

/// Nothing here yet: a glyph, a sentence, and at most one way forward.
public struct EmptyState: View {
    private let icon: SoundsibleIcon
    private let title: String
    private let message: String?
    private let actionTitle: String?
    private let action: (() -> Void)?
    private let design = DesignAppearance()

    public init(
        icon: SoundsibleIcon,
        title: String,
        message: String? = nil,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil
    ) {
        self.icon = icon
        self.title = title
        self.message = message
        self.actionTitle = actionTitle
        self.action = action
    }

    public var body: some View {
        VStack(spacing: design.density.spaceMd) {
            IconView(icon, size: design.density.iconLg * 1.5)
                .foregroundStyle(design.palette.inkTertiary.swiftUIColor)
            VStack(spacing: design.density.spaceXs) {
                Text(title)
                    .font(design.font(.title))
                    .foregroundStyle(design.palette.inkPrimary.swiftUIColor)
                    .accessibilityAddTraits(.isHeader)
                if let message, !message.isEmpty {
                    Text(message)
                        .font(design.font(.label))
                        .foregroundStyle(design.palette.inkSecondary.swiftUIColor)
                }
            }
            .multilineTextAlignment(.center)
            if let actionTitle, let action {
                ActionButton(actionTitle, tone: .primary, action: action)
            }
        }
        .padding(design.density.space2xl)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
    }
}
#endif
