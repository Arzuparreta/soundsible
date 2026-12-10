#if canImport(SwiftUI)
import SwiftUI

/// The shared content row. The screen supplies navigation, playback, and actions.
public struct MediaRow: View {
    private let title: String
    private let subtitle: String
    private let duration: Int?
    private let isDownloaded: Bool
    private let design = DesignAppearance()

    public init(title: String, subtitle: String = "", duration: Int? = nil, isDownloaded: Bool = false) {
        self.title = title
        self.subtitle = subtitle
        self.duration = duration
        self.isDownloaded = isDownloaded
    }

    public var body: some View {
        HStack(spacing: design.density.spaceMd) {
            VStack(alignment: .leading, spacing: design.density.space2xs) {
                Text(title)
                    .lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if isDownloaded {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Available offline")
            }
            if let duration {
                Text(Duration.seconds(duration).formatted(.time(pattern: .minuteSecond)))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, design.density.space2xs)
        .contentShape(Rectangle())
    }
}
#endif
