#if canImport(SwiftUI)
import SwiftUI

public struct ProgressRing: View {
    public enum Tone: Sendable {
        case standard
        case download
        case onAccent
    }

    private let progress: Double?
    private let size: CGFloat
    private let tone: Tone
    private let accessibilityLabel: String?
    private let design = DesignAppearance()

    public init(
        progress: Double? = nil,
        size: CGFloat = 20,
        tone: Tone = .standard,
        accessibilityLabel: String? = nil
    ) {
        self.progress = progress
        self.size = size
        self.tone = tone
        self.accessibilityLabel = accessibilityLabel
    }

    private var strokeColor: Color {
        switch tone {
        case .standard: design.resolvedAccentInk.swiftUIColor
        case .download: design.palette.downloadInk.swiftUIColor
        case .onAccent: design.resolvedInkOnAccent.swiftUIColor
        }
    }

    private var trackColor: Color {
        switch tone {
        case .onAccent: design.resolvedInkOnAccent.withOpacity(0.24).swiftUIColor
        case .standard, .download: design.palette.hairline.swiftUIColor
        }
    }

    public var body: some View {
        let lineWidth = max(1.5, DesignTokens.progressRingWidth)
        ZStack {
            Circle()
                .stroke(trackColor, lineWidth: lineWidth)

            if let progress {
                let clamped = min(max(progress, 0), 1)
                Circle()
                    .trim(from: 0, to: clamped)
                    .stroke(strokeColor, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(design.effectiveReduceMotion ? nil : .easeOut(duration: 0.2), value: clamped)
            } else if design.effectiveReduceMotion {
                Circle()
                    .trim(from: 0, to: 0.72)
                    .stroke(strokeColor, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            } else {
                TimelineView(.animation) { context in
                    let angle = context.date.timeIntervalSinceReferenceDate
                        .truncatingRemainder(dividingBy: 0.9) / 0.9 * 360
                    Circle()
                        .trim(from: 0, to: 0.72)
                        .stroke(strokeColor, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                        .rotationEffect(.degrees(angle - 90))
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(accessibilityLabel == nil)
        .accessibilityLabel(accessibilityLabel ?? "")
        .accessibilityValue(progress.map { "\(Int(($0 * 100).rounded()))%" } ?? "")
    }
}
#endif
