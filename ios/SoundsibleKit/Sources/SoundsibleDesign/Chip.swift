#if canImport(SwiftUI)
import SwiftUI

public struct ChipOption<Value: Hashable & Sendable>: Identifiable, Sendable {
    public let id: Value
    public let label: String
    public let systemImage: String?
    public let count: Int?

    public init(value: Value, label: String, systemImage: String? = nil, count: Int? = nil) {
        self.id = value
        self.label = label
        self.systemImage = systemImage
        self.count = count
    }
}

private struct ChipChromeModifier: ViewModifier {
    let isSelected: Bool
    private let design = DesignAppearance()

    func body(content: Content) -> some View {
        content
            .font(.subheadline.weight(.medium))
            .foregroundStyle(isSelected ? design.resolvedInkOnAccent.swiftUIColor : design.palette.inkPrimary.swiftUIColor)
            .padding(.horizontal, design.density.spaceMd)
            .frame(minHeight: design.density.pillH)
            .background(
                isSelected ? design.resolvedAccent.swiftUIColor : design.palette.bgElevated.swiftUIColor,
                in: Capsule()
            )
            .overlay {
                if !isSelected {
                    Capsule().stroke(design.palette.hairline.swiftUIColor, lineWidth: 1)
                }
            }
            .contentShape(Capsule())
    }
}

public extension View {
    func chipChrome(isSelected: Bool = false) -> some View {
        modifier(ChipChromeModifier(isSelected: isSelected))
    }
}

public struct Chip: View {
    private let label: String
    private let systemImage: String?
    private let count: Int?
    private let isSelected: Bool
    private let showCheckmark: Bool
    private let action: () -> Void
    private let design = DesignAppearance()

    public init(
        _ label: String,
        systemImage: String? = nil,
        count: Int? = nil,
        isSelected: Bool,
        showCheckmark: Bool = true,
        action: @escaping () -> Void
    ) {
        self.label = label
        self.systemImage = systemImage
        self.count = count
        self.isSelected = isSelected
        self.showCheckmark = showCheckmark
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: design.density.spaceXs) {
                if showCheckmark && isSelected {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.semibold))
                        .accessibilityHidden(true)
                } else if let systemImage {
                    Image(systemName: systemImage)
                        .font(.caption.weight(.semibold))
                        .accessibilityHidden(true)
                }
                Text(label)
                    .lineLimit(1)
                if let count {
                    Text("\(count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(isSelected ? design.resolvedInkOnAccent.withOpacity(0.8).swiftUIColor : design.palette.inkTertiary.swiftUIColor)
                }
            }
            .chipChrome(isSelected: isSelected)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

public struct ScrollableChipBar<Content: View>: View {
    private let content: Content
    private let design = DesignAppearance()

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: design.density.spaceSm) {
                content
            }
            .padding(.horizontal, design.density.gutter)
        }
    }
}

public struct ChipGroup<Value: Hashable & Sendable>: View {
    private let groupLabel: String
    private let options: [ChipOption<Value>]
    @Binding private var selection: Value
    private let axis: Axis
    private let design = DesignAppearance()

    public init(
        label: String,
        options: [ChipOption<Value>],
        selection: Binding<Value>,
        axis: Axis = .vertical
    ) {
        self.groupLabel = label
        self.options = options
        self._selection = selection
        self.axis = axis
    }

    public var body: some View {
        Group {
            switch axis {
            case .horizontal:
                ScrollableChipBar {
                    chips
                }
            case .vertical:
                WrappingRowLayout(horizontalSpacing: design.density.spaceSm, verticalSpacing: design.density.spaceSm) {
                    chips
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(groupLabel)
    }

    @ViewBuilder
    private var chips: some View {
        ForEach(options) { option in
            Chip(
                option.label,
                systemImage: option.systemImage,
                count: option.count,
                isSelected: selection == option.id,
                showCheckmark: false
            ) {
                selection = option.id
            }
        }
    }
}

/// Wrapping horizontal layout matching `ChipGroup` and `ActionBar` wrapping semantics.
public struct WrappingRowLayout: Layout {
    private let horizontalSpacing: CGFloat
    private let verticalSpacing: CGFloat

    public init(horizontalSpacing: CGFloat = 8, verticalSpacing: CGFloat = 8) {
        self.horizontalSpacing = horizontalSpacing
        self.verticalSpacing = verticalSpacing
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        return arrange(sizes: sizes, maxWidth: maxWidth).size
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let layout = arrange(sizes: sizes, maxWidth: bounds.width)
        for (subview, origin) in zip(subviews, layout.origins) {
            subview.place(
                at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y),
                proposal: .unspecified
            )
        }
    }

    private func arrange(sizes: [CGSize], maxWidth: CGFloat) -> (size: CGSize, origins: [CGPoint]) {
        var origins: [CGPoint] = []
        var cursorX: CGFloat = 0
        var cursorY: CGFloat = 0
        var lineHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for size in sizes {
            if cursorX > 0, cursorX + size.width > maxWidth {
                cursorX = 0
                cursorY += lineHeight + verticalSpacing
                lineHeight = 0
            }
            origins.append(CGPoint(x: cursorX, y: cursorY))
            cursorX += size.width + horizontalSpacing
            usedWidth = max(usedWidth, cursorX - horizontalSpacing)
            lineHeight = max(lineHeight, size.height)
        }

        let totalHeight = sizes.isEmpty ? 0 : cursorY + lineHeight
        return (CGSize(width: maxWidth.isFinite ? maxWidth : usedWidth, height: totalHeight), origins)
    }
}
#endif
