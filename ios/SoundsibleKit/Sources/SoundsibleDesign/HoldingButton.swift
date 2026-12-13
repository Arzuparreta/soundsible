import Foundation

public enum HoldingState: Equatable, Sendable {
    case unsaved
    case streaming
    case downloading(Double?)
    case owned
}

public struct HoldingButtonLabels: Equatable, Sendable {
    public let unsaved: String
    public let streaming: String
    public let downloading: String
    public let owned: String

    public init(unsaved: String, streaming: String, downloading: String, owned: String) {
        self.unsaved = unsaved
        self.streaming = streaming
        self.downloading = downloading
        self.owned = owned
    }

    public func label(for state: HoldingState) -> String {
        switch state {
        case .unsaved: unsaved
        case .streaming: streaming
        case .downloading: downloading
        case .owned: owned
        }
    }
}

#if canImport(SwiftUI)
import SwiftUI

public struct HoldingButton: View {
    private let state: HoldingState
    private let labels: HoldingButtonLabels
    private let compact: Bool
    private let framed: Bool
    private let hideOwned: Bool
    private let action: () -> Void
    private let design = DesignAppearance()

    public init(
        state: HoldingState,
        labels: HoldingButtonLabels,
        compact: Bool = false,
        framed: Bool = false,
        hideOwned: Bool = false,
        action: @escaping () -> Void
    ) {
        self.state = state
        self.labels = labels
        self.compact = compact
        self.framed = framed
        self.hideOwned = hideOwned
        self.action = action
    }

    public var body: some View {
        if !(hideOwned && state == .owned) {
            let slotSize: CGFloat = compact ? 32 : 40
            let iconSize: CGFloat = compact ? 15 : 18
            Group {
                if case let .downloading(fraction) = state {
                    ProgressRing(
                        progress: fraction,
                        size: iconSize + 2,
                        tone: .download,
                        accessibilityLabel: labels.downloading
                    )
                    .frame(width: slotSize, height: slotSize)
                } else {
                    Button(action: action) {
                        Image(systemName: symbol)
                            .font(.system(size: iconSize, weight: .semibold))
                            .foregroundStyle(foreground)
                            .frame(width: slotSize, height: slotSize)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(state == .owned)
                    .accessibilityLabel(labels.label(for: state))
                }
            }
            .background {
                if framed {
                    Circle().fill(state == .owned ? design.resolvedAccent.withOpacity(0.16).swiftUIColor : design.palette.bgElevated.swiftUIColor)
                }
            }
            .overlay {
                if framed {
                    Circle().stroke(design.palette.hairline.swiftUIColor, lineWidth: 1)
                }
            }
        }
    }

    private var symbol: String {
        switch state {
        case .unsaved: "plus"
        case .streaming: "arrow.down.circle"
        case .downloading: "arrow.down.circle"
        case .owned: "checkmark"
        }
    }

    private var foreground: Color {
        switch state {
        case .unsaved, .streaming: design.palette.inkSecondary.swiftUIColor
        case .downloading, .owned: design.palette.downloadInk.swiftUIColor
        }
    }
}
#endif
