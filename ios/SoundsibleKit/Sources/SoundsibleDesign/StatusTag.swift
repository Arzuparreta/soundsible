import Foundation

public enum DesignStatusTone: String, Equatable, Hashable, Sendable {
    case neutral
    case accent
    case info
    case success
    case warning
    case danger
}

#if canImport(SwiftUI)
import SwiftUI

public extension DesignStatusTone {
    func foregroundColor(in appearance: DesignAppearance) -> Color {
        switch self {
        case .neutral: appearance.palette.inkSecondary.swiftUIColor
        case .accent: appearance.resolvedAccentInk.swiftUIColor
        case .info: appearance.palette.info.swiftUIColor
        case .success: appearance.palette.success.swiftUIColor
        case .warning: appearance.palette.warning.swiftUIColor
        case .danger: appearance.palette.danger.swiftUIColor
        }
    }

    func backgroundColor(in appearance: DesignAppearance) -> Color {
        switch self {
        case .neutral: appearance.palette.bgElevated.swiftUIColor
        case .accent: appearance.resolvedAccent.withOpacity(0.16).swiftUIColor
        case .info: appearance.palette.info.withOpacity(0.16).swiftUIColor
        case .success: appearance.palette.success.withOpacity(0.16).swiftUIColor
        case .warning: appearance.palette.warning.withOpacity(0.16).swiftUIColor
        case .danger: appearance.palette.danger.withOpacity(0.16).swiftUIColor
        }
    }
}

public struct StatusTag: View {
    private let text: String
    private let tone: DesignStatusTone
    private let systemImage: String?
    private let design = DesignAppearance()

    public init(_ text: String, tone: DesignStatusTone = .neutral, systemImage: String? = nil) {
        self.text = text
        self.tone = tone
        self.systemImage = systemImage
    }

    public var body: some View {
        HStack(spacing: design.density.spaceXs) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: design.density.textMicro, weight: .semibold))
            }
            Text(text)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(tone.foregroundColor(in: design))
        .padding(.horizontal, design.density.spaceSm)
        .padding(.vertical, design.density.spaceXs)
        .background(tone.backgroundColor(in: design), in: Capsule())
    }
}
#endif
