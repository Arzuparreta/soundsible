import SoundsibleDesign
import SwiftUI

/// The sign-in form's parts, after `Login.module.css`: a label over an inset
/// input that takes the accent ring on focus.

/// A labelled field; the label is optional for the station address.
struct PairingField<Content: View>: View {
    let label: String?
    @ViewBuilder let content: Content

    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.density.spaceXs) {
            if let label {
                Text(label)
                    .font(theme.font(.label, weight: .medium))
                    .foregroundStyle(theme.palette.inkSecondary.swiftUIColor)
            }
            content
        }
    }
}

/// The input chrome: bgInset fill, hairline border, accent border and faint
/// ring while focused.
private struct PairingInputChrome: ViewModifier {
    let isFocused: Bool
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: DesignTokens.radiusSm)
        content
            .font(theme.font(.body))
            .foregroundStyle(theme.palette.inkPrimary.swiftUIColor)
            .padding(theme.density.spaceMd)
            .frame(minHeight: theme.density.controlH)
            .background(
                isFocused ? theme.palette.bgRaised.swiftUIColor : theme.palette.bgInset.swiftUIColor,
                in: shape
            )
            .overlay {
                shape.stroke(
                    isFocused ? theme.accentColor : theme.palette.hairline.swiftUIColor,
                    lineWidth: 1
                )
            }
            .overlay {
                if isFocused {
                    shape.stroke(theme.palette.accentFaint.swiftUIColor, lineWidth: 3).padding(-1.5)
                }
            }
    }
}

/// A single-line text input.
struct PairingTextField: View {
    let label: String?
    let prompt: String
    @Binding var text: String
    var contentType: UITextContentType?
    var keyboard: UIKeyboardType = .default
    var capitalization: TextInputAutocapitalization = .never

    @FocusState private var focused: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        PairingField(label: label) {
            TextField(
                "",
                text: $text,
                prompt: Text(prompt).foregroundStyle(theme.palette.inkTertiary.swiftUIColor)
            )
            .textContentType(contentType)
            .keyboardType(keyboard)
            .textInputAutocapitalization(capitalization)
            .autocorrectionDisabled()
            .focused($focused)
            .modifier(PairingInputChrome(isFocused: focused))
            .accessibilityLabel(label ?? prompt)
        }
    }
}

/// A password or token input with the eye toggle beside it.
struct PairingSecretField: View {
    let label: String
    @Binding var text: String
    var contentType: UITextContentType?
    @Binding var isRevealed: Bool

    @FocusState private var focused: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        PairingField(label: label) {
            HStack(spacing: theme.density.spaceSm) {
                Group {
                    if isRevealed {
                        TextField("", text: $text)
                    } else {
                        SecureField("", text: $text)
                    }
                }
                .textContentType(contentType)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focused)
                .modifier(PairingInputChrome(isFocused: focused))
                .accessibilityLabel(label)

                Button {
                    isRevealed.toggle()
                } label: {
                    Image(systemName: isRevealed ? "eye.slash" : "eye")
                        .font(theme.font(.body))
                        .foregroundStyle(theme.palette.inkSecondary.swiftUIColor)
                        .frame(width: 44, height: theme.density.controlH)
                        .background(
                            theme.palette.bgInset.swiftUIColor,
                            in: RoundedRectangle(cornerRadius: DesignTokens.radiusSm)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: DesignTokens.radiusSm)
                                .stroke(theme.palette.hairline.swiftUIColor, lineWidth: 1)
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(StationMessages.shell(isRevealed ? "password.hide" : "password.show"))
                .accessibilityAddTraits(isRevealed ? .isSelected : [])
            }
        }
    }
}

/// A full-width capsule button: the accent fill for the form's main action,
/// the elevated surface for the rest.
struct PairingButton: View {
    enum Style { case primary, secondary }

    let title: String
    var systemImage: String?
    var style: Style = .primary
    var isLoading = false
    let action: () -> Void

    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: theme.density.spaceSm) {
                if isLoading {
                    ProgressRing(progress: nil, size: theme.density.iconSm, tone: style == .primary ? .onAccent : .standard)
                } else if let systemImage {
                    Image(systemName: systemImage).font(theme.font(.label, weight: .semibold))
                }
                Text(title)
                    .font(theme.font(.label, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(style == .primary ? theme.inkOnAccent.swiftUIColor : theme.palette.inkPrimary.swiftUIColor)
            .frame(maxWidth: .infinity, minHeight: theme.density.controlH)
            .background(
                style == .primary ? theme.accentColor : theme.palette.bgElevated.swiftUIColor,
                in: Capsule()
            )
            .overlay {
                if style == .secondary { Capsule().stroke(theme.palette.hairline.swiftUIColor, lineWidth: 1) }
            }
            .contentShape(Capsule())
            .opacity(isEnabled ? 1 : 0.45)
        }
        .buttonStyle(.plain)
    }
}
