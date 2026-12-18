#if canImport(SwiftUI)
import SwiftUI

/// A row for native grouped lists (`List`, `Form`): the system supplies the
/// grouping, separators and disclosure chevrons, these supply the type, glyph
/// and ink. Put `.settingsListChrome()` on the list.
public struct SettingsRow<Trailing: View>: View {
    private let icon: SoundsibleIcon?
    private let title: String
    private let subtitle: String?
    private let trailing: Trailing
    private let design = DesignAppearance()

    public init(
        _ title: String,
        subtitle: String? = nil,
        icon: SoundsibleIcon? = nil,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.trailing = trailing()
    }

    public var body: some View {
        HStack(spacing: design.density.spaceMd) {
            if let icon {
                IconView(icon, size: design.density.iconMd)
                    .foregroundStyle(design.palette.inkSecondary.swiftUIColor)
                    .frame(width: design.density.iconLg)
            }
            VStack(alignment: .leading, spacing: design.density.space2xs) {
                Text(title)
                    .font(design.font(.body))
                    .foregroundStyle(design.palette.inkPrimary.swiftUIColor)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(design.font(.caption))
                        .foregroundStyle(design.palette.inkSecondary.swiftUIColor)
                }
            }
            Spacer(minLength: design.density.spaceSm)
            trailing
        }
        .frame(minHeight: design.density.controlH)
        .contentShape(Rectangle())
        .listRowBackground(design.palette.bgRaised.swiftUIColor)
        .listRowSeparatorTint(design.palette.hairline.swiftUIColor)
    }
}

public extension SettingsRow where Trailing == EmptyView {
    init(_ title: String, subtitle: String? = nil, icon: SoundsibleIcon? = nil) {
        self.init(title, subtitle: subtitle, icon: icon) { EmptyView() }
    }
}

/// A row with a switch.
public struct SettingsToggleRow: View {
    private let title: String
    private let subtitle: String?
    private let icon: SoundsibleIcon?
    @Binding private var isOn: Bool

    public init(_ title: String, subtitle: String? = nil, icon: SoundsibleIcon? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self._isOn = isOn
    }

    public var body: some View {
        SettingsRow(title, subtitle: subtitle, icon: icon) {
            Toggle(title, isOn: $isOn).labelsHidden()
        }
        .accessibilityElement(children: .combine)
    }
}

/// A row that reads out a value.
public struct SettingsValueRow: View {
    private let title: String
    private let value: String
    private let icon: SoundsibleIcon?
    private let design = DesignAppearance()

    public init(_ title: String, value: String, icon: SoundsibleIcon? = nil) {
        self.title = title
        self.value = value
        self.icon = icon
    }

    public var body: some View {
        SettingsRow(title, icon: icon) {
            Text(value)
                .font(design.font(.body))
                .foregroundStyle(design.palette.inkSecondary.swiftUIColor)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The label of a `NavigationLink` inside a list, which draws its own chevron.
/// Pass `showsChevron` only outside a list.
public struct SettingsNavigationRow: View {
    private let title: String
    private let subtitle: String?
    private let value: String?
    private let icon: SoundsibleIcon?
    private let showsChevron: Bool
    private let design = DesignAppearance()

    public init(
        _ title: String,
        subtitle: String? = nil,
        value: String? = nil,
        icon: SoundsibleIcon? = nil,
        showsChevron: Bool = false
    ) {
        self.title = title
        self.subtitle = subtitle
        self.value = value
        self.icon = icon
        self.showsChevron = showsChevron
    }

    public var body: some View {
        SettingsRow(title, subtitle: subtitle, icon: icon) {
            HStack(spacing: design.density.spaceXs) {
                if let value {
                    Text(value)
                        .font(design.font(.body))
                        .foregroundStyle(design.palette.inkSecondary.swiftUIColor)
                }
                if showsChevron {
                    IconView(.chevronRight, size: design.density.iconSm)
                        .foregroundStyle(design.palette.inkTertiary.swiftUIColor)
                }
            }
        }
    }
}

private struct SettingsListChromeModifier: ViewModifier {
    private let design = DesignAppearance()

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background { design.palette.bgBase.swiftUIColor.ignoresSafeArea() }
    }
}

public extension View {
    /// Paints a native grouped list on the `bgBase` canvas; `SettingsRow` sets
    /// its own `bgRaised` row background.
    func settingsListChrome() -> some View {
        modifier(SettingsListChromeModifier())
    }
}
#endif
