#if canImport(SwiftUI)
import SwiftUI

/// A transport glyph (previous, next, shuffle, repeat) at the player's size.
public struct PlayerGlyphButton: View {
    private let icon: SoundsibleIcon
    private let label: String
    private let isActive: Bool
    private let size: CGFloat
    private let action: () -> Void
    private let design = DesignAppearance()

    public init(
        _ icon: SoundsibleIcon,
        label: String,
        isActive: Bool = false,
        size: CGFloat = 28,
        action: @escaping () -> Void
    ) {
        self.icon = icon
        self.label = label
        self.isActive = isActive
        self.size = size
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            IconView(icon, size: size)
                .foregroundStyle(isActive
                    ? design.resolvedAccentInk.swiftUIColor
                    : design.palette.inkPrimary.swiftUIColor)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

/// The primary play / pause control: an accent disc with the glyph on top.
public struct PlayerPlayButton: View {
    private let isPlaying: Bool
    private let label: String
    private let diameter: CGFloat
    private let action: () -> Void
    private let design = DesignAppearance()

    public init(isPlaying: Bool, label: String, diameter: CGFloat = 68, action: @escaping () -> Void) {
        self.isPlaying = isPlaying
        self.label = label
        self.diameter = diameter
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            IconView(isPlaying ? .pauseFilled : .playFilled, size: diameter * 0.42)
                .foregroundStyle(design.resolvedInkOnAccent.swiftUIColor)
                .frame(width: diameter, height: diameter)
                .background(design.resolvedAccent.swiftUIColor, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// The two-way Normal / DJ switch at the top of the player.
public struct PlayerModeSwitch<Value: Hashable>: View {
    public struct Option {
        public let value: Value
        public let title: String
        public init(_ value: Value, _ title: String) {
            self.value = value
            self.title = title
        }
    }

    private let options: [Option]
    private let selection: Value
    private let label: String
    private let onSelect: (Value) -> Void
    private let design = DesignAppearance()

    public init(options: [Option], selection: Value, label: String, onSelect: @escaping (Value) -> Void) {
        self.options = options
        self.selection = selection
        self.label = label
        self.onSelect = onSelect
    }

    public var body: some View {
        HStack(spacing: 2) {
            ForEach(options.indices, id: \.self) { index in
                let option = options[index]
                let selected = option.value == selection
                Button { onSelect(option.value) } label: {
                    Text(option.title)
                        .font(design.font(.label, weight: .semibold))
                        .foregroundStyle(selected
                            ? design.resolvedInkOnAccent.swiftUIColor
                            : design.palette.inkSecondary.swiftUIColor)
                        .lineLimit(1)
                        .padding(.horizontal, design.density.spaceMd)
                        .frame(minHeight: 34)
                        .background(selected ? design.resolvedAccent.swiftUIColor : .clear, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(design.palette.bgElevated.swiftUIColor, in: Capsule())
        .overlay(Capsule().stroke(design.palette.hairline.swiftUIColor, lineWidth: 1))
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}
#endif
