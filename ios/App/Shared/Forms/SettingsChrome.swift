import SoundsibleCore
import SoundsibleDesign
import SwiftUI

/// The ink a settings label is drawn in.
enum SettingsInk {
    case primary, secondary, tertiary, accent, danger, warning

    @MainActor
    func color(in theme: Theme) -> Color {
        switch self {
        case .primary: theme.palette.inkPrimary.swiftUIColor
        case .secondary: theme.palette.inkSecondary.swiftUIColor
        case .tertiary: theme.palette.inkTertiary.swiftUIColor
        case .accent: theme.accent.swiftUIColor
        case .danger: theme.palette.danger.swiftUIColor
        case .warning: theme.palette.warning.swiftUIColor
        }
    }
}

private struct ThemedFontModifier: ViewModifier {
    @Environment(\.theme) private var theme
    let role: TextRole
    let weight: TextWeight?
    let ink: SettingsInk?

    func body(content: Content) -> some View {
        if let ink {
            content.font(theme.font(role, weight: weight)).foregroundStyle(ink.color(in: theme))
        } else {
            content.font(theme.font(role, weight: weight))
        }
    }
}

private struct SettingsRowChromeModifier: ViewModifier {
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content
            .font(theme.font(.body))
            .frame(minHeight: theme.density.controlH)
            .listRowBackground(theme.palette.bgRaised.swiftUIColor)
            .listRowSeparatorTint(theme.palette.hairline.swiftUIColor)
    }
}

private struct SettingsScreenModifier: ViewModifier {
    let title: String

    func body(content: Content) -> some View {
        content
            .settingsListChrome()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
    }
}

extension View {
    /// A text role in the app's type, optionally in a settings ink.
    func themedFont(_ role: TextRole, weight: TextWeight? = nil, ink: SettingsInk? = nil) -> some View {
        modifier(ThemedFontModifier(role: role, weight: weight, ink: ink))
    }

    /// Raised row, token separator and body type, for a native control that
    /// is not one of the `SettingsRow` family (picker, stepper, field, button).
    func settingsRowChrome() -> some View {
        modifier(SettingsRowChromeModifier())
    }

    /// A native grouped list on the token canvas with an inline title.
    func settingsScreen(_ title: String) -> some View {
        modifier(SettingsScreenModifier(title: title))
    }
}

/// A grouped-list section whose header and footer are set in the app's type,
/// as the web's group label and note: sentence case, secondary ink.
struct SettingsSection<Content: View>: View {
    private let title: String?
    private let footer: String?
    private let content: Content

    init(_ title: String? = nil, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footer = footer
        self.content = content()
    }

    var body: some View {
        Section {
            content
        } header: {
            if let title {
                Text(title)
                    .themedFont(.label, weight: .semibold, ink: .secondary)
                    .textCase(nil)
            }
        } footer: {
            if let footer {
                Text(footer).themedFont(.label, ink: .secondary)
            }
        }
    }
}

/// A row that does something: a button in the accent ink, or the danger ink.
struct SettingsActionRow: View {
    let title: String
    var role: ButtonRole?
    var action: () -> Void

    init(_ title: String, role: ButtonRole? = nil, action: @escaping () -> Void) {
        self.title = title
        self.role = role
        self.action = action
    }

    var body: some View {
        Button(role: role, action: action) {
            Text(title)
                .themedFont(.body, ink: role == .destructive ? .danger : .accent)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .settingsRowChrome()
    }
}

/// Secondary words in a list: an empty or explanatory line.
struct SettingsCaptionRow: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .themedFont(.label, ink: .secondary)
            .settingsRowChrome()
    }
}

struct SettingsLoadingRow: View {
    var body: some View {
        HStack(spacing: 12) {
            ProgressView()
            Text(StationMessages.shell("common.loading")).themedFont(.body, ink: .secondary)
        }
        .settingsRowChrome()
    }
}

/// A failure with its way forward.
struct SettingsRetryRow: View {
    let message: String
    let onRetry: () -> Void

    var body: some View {
        FormNoticeBanner(
            tone: .warning,
            message: message,
            actionTitle: StationMessages.shell("common.retry"),
            onAction: onRetry
        )
    }
}

/// A label with its value, on a native stepper.
struct SettingsStepperRow: View {
    let title: String
    let value: String
    @Binding var number: Double
    let range: ClosedRange<Double>
    let step: Double

    var body: some View {
        Stepper(value: $number, in: range, step: step) {
            HStack {
                Text(title)
                Spacer()
                Text(value).themedFont(.body, ink: .secondary)
            }
        }
        .settingsRowChrome()
    }
}

/// A text field in a settings list.
struct SettingsFieldRow: View {
    let placeholder: String
    @Binding var text: String

    var body: some View {
        TextField(placeholder, text: $text)
            .settingsRowChrome()
    }
}

/// A label with a status tag on the right.
struct SettingsTagRow: View {
    let title: String
    let tag: String
    var tone: DesignStatusTone = .neutral

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            StatusTag(tag, tone: tone)
        }
        .settingsRowChrome()
    }
}
