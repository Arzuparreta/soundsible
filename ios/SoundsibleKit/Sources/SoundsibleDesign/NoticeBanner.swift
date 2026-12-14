#if canImport(SwiftUI)
import SwiftUI

public struct NoticeBanner: View {
    private let tone: DesignStatusTone
    private let title: String?
    private let message: String
    private let systemImage: String?
    private let actionTitle: String?
    private let onAction: (() -> Void)?
    private let dismissLabel: String?
    private let onDismiss: (() -> Void)?
    private let design = DesignAppearance()

    public init(
        tone: DesignStatusTone = .neutral,
        title: String? = nil,
        message: String,
        systemImage: String? = nil,
        actionTitle: String? = nil,
        onAction: (() -> Void)? = nil,
        dismissLabel: String? = nil,
        onDismiss: (() -> Void)? = nil
    ) {
        self.tone = tone
        self.title = title
        self.message = message
        self.systemImage = systemImage
        self.actionTitle = actionTitle
        self.onAction = onAction
        self.dismissLabel = dismissLabel
        self.onDismiss = onDismiss
    }

    private var defaultSymbol: String? {
        switch tone {
        case .neutral: nil
        case .accent, .info: "info.circle.fill"
        case .success: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .danger: "exclamationmark.octagon.fill"
        }
    }

    public var body: some View {
        HStack(alignment: .top, spacing: design.density.spaceMd) {
            if let symbol = systemImage ?? defaultSymbol {
                Image(systemName: symbol)
                    .foregroundStyle(tone.foregroundColor(in: design))
                    .font(.body)
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: design.density.spaceXs) {
                if let title, !title.isEmpty {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(design.palette.inkPrimary.swiftUIColor)
                }
                Text(message)
                    .font(.callout)
                    .foregroundStyle(design.palette.inkSecondary.swiftUIColor)
                    .fixedSize(horizontal: false, vertical: true)
                if let actionTitle, let onAction {
                    Button(actionTitle, action: onAction)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(tone.foregroundColor(in: design))
                        .padding(.top, design.density.space2xs)
                }
            }

            Spacer(minLength: 0)

            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(design.palette.inkSecondary.swiftUIColor)
                        .frame(minWidth: design.density.controlH, minHeight: design.density.controlH)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(dismissLabel ?? "")
                .accessibilityHidden(dismissLabel?.isEmpty != false)
            }
        }
        .padding(design.density.spaceMd)
        .background(design.palette.bgRaised.swiftUIColor, in: .rect(cornerRadius: DesignTokens.radiusMd))
        .overlay {
            RoundedRectangle(cornerRadius: DesignTokens.radiusMd)
                .stroke(
                    tone == .neutral ? design.palette.hairline.swiftUIColor : tone.foregroundColor(in: design).opacity(0.35),
                    lineWidth: 1
                )
        }
        .accessibilityElement(children: .contain)
    }
}
#endif
