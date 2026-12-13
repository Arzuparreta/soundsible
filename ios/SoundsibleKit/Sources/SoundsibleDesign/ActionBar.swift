#if canImport(SwiftUI)
import SwiftUI

public struct ActionButton: View {
    public enum Tone: Sendable {
        case primary
        case secondary
        case destructive
    }

    private let title: String
    private let systemImage: String?
    private let tone: Tone
    private let isLoading: Bool
    private let isPressed: Bool
    private let compactLabelOnly: Bool
    private let action: () -> Void
    private let design = DesignAppearance()

    public init(
        _ title: String,
        systemImage: String? = nil,
        tone: Tone = .secondary,
        isLoading: Bool = false,
        isPressed: Bool = false,
        compactLabelOnly: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.tone = tone
        self.isLoading = isLoading
        self.isPressed = isPressed
        self.compactLabelOnly = compactLabelOnly
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: design.density.spaceSm) {
                if isLoading {
                    ProgressRing(
                        progress: nil,
                        size: design.density.iconSm,
                        tone: tone == .primary ? .onAccent : .standard
                    )
                } else if let systemImage {
                    Image(systemName: systemImage)
                        .font(.subheadline.weight(.semibold))
                }
                if !compactLabelOnly {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, compactLabelOnly ? 0 : design.density.spaceLg)
            .frame(minWidth: design.density.controlH, minHeight: design.density.controlH)
            .background(background, in: Capsule())
            .overlay {
                if tone == .secondary && !isPressed {
                    Capsule().stroke(design.palette.hairline.swiftUIColor, lineWidth: 1)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isLoading)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isPressed ? .isSelected : [])
    }

    private var foreground: Color {
        switch tone {
        case .primary: design.resolvedInkOnAccent.swiftUIColor
        case .destructive: design.palette.inkOnDanger.swiftUIColor
        case .secondary: isPressed ? design.resolvedInkOnAccent.swiftUIColor : design.palette.inkPrimary.swiftUIColor
        }
    }

    private var background: Color {
        switch tone {
        case .primary: design.resolvedAccent.swiftUIColor
        case .destructive: design.palette.danger.swiftUIColor
        case .secondary: isPressed ? design.resolvedAccent.swiftUIColor : design.palette.bgElevated.swiftUIColor
        }
    }
}

public struct IconAction: View {
    private let systemImage: String
    private let label: String
    private let isActive: Bool
    private let action: () -> Void
    private let design = DesignAppearance()

    public init(systemImage: String, label: String, isActive: Bool = false, action: @escaping () -> Void) {
        self.systemImage = systemImage
        self.label = label
        self.isActive = isActive
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.body.weight(.semibold))
                .foregroundStyle(isActive ? design.resolvedInkOnAccent.swiftUIColor : design.palette.inkPrimary.swiftUIColor)
                .frame(minWidth: design.density.controlH, minHeight: design.density.controlH)
                .background(
                    isActive ? design.resolvedAccent.swiftUIColor : design.palette.bgElevated.swiftUIColor,
                    in: Circle()
                )
                .overlay {
                    if !isActive {
                        Circle().stroke(design.palette.hairline.swiftUIColor, lineWidth: 1)
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

public struct BookmarkButton: View {
    private let isBookmarked: Bool
    private let label: String
    private let isBusy: Bool
    private let action: () -> Void
    private let design = DesignAppearance()

    public init(isBookmarked: Bool, label: String, isBusy: Bool = false, action: @escaping () -> Void) {
        self.isBookmarked = isBookmarked
        self.label = label
        self.isBusy = isBusy
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Group {
                if isBusy {
                    ProgressRing(
                        progress: nil,
                        size: design.density.iconSm,
                        tone: isBookmarked ? .onAccent : .standard
                    )
                } else {
                    Image(systemName: isBookmarked ? "bookmark.fill" : "bookmark")
                        .font(.body.weight(.semibold))
                }
            }
            .foregroundStyle(isBookmarked ? design.resolvedInkOnAccent.swiftUIColor : design.palette.inkPrimary.swiftUIColor)
            .frame(minWidth: design.density.controlH, minHeight: design.density.controlH)
            .background(
                isBookmarked ? design.resolvedAccent.swiftUIColor : design.palette.bgElevated.swiftUIColor,
                in: Circle()
            )
            .overlay {
                if !isBookmarked {
                    Circle().stroke(design.palette.hairline.swiftUIColor, lineWidth: 1)
                }
            }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isBookmarked ? .isSelected : [])
    }
}

public struct ActionBar<Content: View>: View {
    private let content: Content
    private let design = DesignAppearance()

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        WrappingRowLayout(horizontalSpacing: design.density.spaceSm, verticalSpacing: design.density.spaceSm) {
            content
        }
    }
}
#endif
