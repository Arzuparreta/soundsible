#if canImport(SwiftUI)
import SwiftUI

/// The player's seek bar: a thin accent-filled track with a thumb that shows
/// while dragging, and the elapsed and total time under it.
///
/// It owns its drag state and nothing else, so a screen can keep the position
/// tick out of its own body by placing this view in a small reader of its own.
public struct PlayerScrubber: View {
    private let position: Double
    private let duration: Double?
    private let label: String
    private let format: (Double) -> String
    private let onSeek: (Double) -> Void
    private let design = DesignAppearance()

    @State private var dragged: Double?

    public init(
        position: Double,
        duration: Double?,
        label: String,
        format: @escaping (Double) -> String,
        onSeek: @escaping (Double) -> Void
    ) {
        self.position = position
        self.duration = duration
        self.label = label
        self.format = format
        self.onSeek = onSeek
    }

    private var isEnabled: Bool { (duration ?? 0) > 0 }

    private func fraction(_ value: Double) -> Double {
        guard let duration, duration > 0 else { return 0 }
        return min(1, max(0, value / duration))
    }

    public var body: some View {
        let shown = dragged ?? position
        VStack(spacing: design.density.spaceXs) {
            GeometryReader { geometry in
                let width = geometry.size.width
                let fill = width * fraction(shown)
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(design.palette.hairlineStrong.swiftUIColor)
                        .frame(height: 5)
                    Capsule()
                        .fill(design.resolvedAccent.swiftUIColor)
                        .frame(width: fill, height: 5)
                    Circle()
                        .fill(design.palette.inkPrimary.swiftUIColor)
                        .frame(width: 14, height: 14)
                        .opacity(dragged == nil ? 0 : 1)
                        .offset(x: max(0, min(width - 14, fill - 7)))
                }
                .frame(height: geometry.size.height)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard let duration, isEnabled else { return }
                            dragged = min(duration, max(0, value.location.x / max(1, width) * duration))
                        }
                        .onEnded { _ in
                            if let target = dragged { onSeek(target) }
                            dragged = nil
                        }
                )
            }
            .frame(height: 24)
            .opacity(isEnabled ? 1 : 0.5)
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityValue(format(shown))
            .accessibilityAdjustableAction { direction in
                guard let duration, isEnabled else { return }
                let step = max(5, duration / 20)
                onSeek(min(duration, max(0, position + (direction == .increment ? step : -step))))
            }

            HStack {
                Text(format(shown))
                Spacer()
                Text(duration.map(format) ?? "--:--")
            }
            .font(design.font(.caption).monospacedDigit())
            .foregroundStyle(design.palette.inkSecondary.swiftUIColor)
        }
    }
}
#endif
