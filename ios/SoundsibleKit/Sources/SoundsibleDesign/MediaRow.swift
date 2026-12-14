#if canImport(SwiftUI)
import SwiftUI

/// The shared content row. The screen supplies navigation, playback, and actions.
public struct MediaRow<Leading: View, Trailing: View>: View {
    private let title: String
    private let subtitle: String
    private let annotation: String?
    private let index: Int?
    private let duration: Int?
    private let isDownloaded: Bool
    private let isPlaying: Bool
    private let isDimmed: Bool
    private let offlineLabel: String
    private let leading: Leading
    private let trailing: Trailing
    private let design = DesignAppearance()

    public init(
        title: String,
        subtitle: String = "",
        annotation: String? = nil,
        index: Int? = nil,
        duration: Int? = nil,
        isDownloaded: Bool = false,
        isPlaying: Bool = false,
        isDimmed: Bool = false,
        offlineLabel: String = "",
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.annotation = annotation
        self.index = index
        self.duration = duration
        self.isDownloaded = isDownloaded
        self.isPlaying = isPlaying
        self.isDimmed = isDimmed
        self.offlineLabel = offlineLabel
        self.leading = leading()
        self.trailing = trailing()
    }

    public var body: some View {
        HStack(spacing: design.density.spaceMd) {
            if let index {
                Text("\(index)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(isPlaying ? design.resolvedAccentInk.swiftUIColor : design.palette.inkTertiary.swiftUIColor)
                    .frame(minWidth: 24, alignment: .trailing)
                    .opacity(isDimmed ? 0.55 : 1)
            }
            if Leading.self != EmptyView.self {
                leading
                    .opacity(isDimmed ? 0.55 : 1)
            }

            VStack(alignment: .leading, spacing: design.density.space2xs) {
                HStack(spacing: design.density.spaceXs) {
                    if isPlaying {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.caption)
                            .foregroundStyle(design.resolvedAccentInk.swiftUIColor)
                            .accessibilityHidden(true)
                    }
                    Text(title)
                        .fontWeight(isPlaying ? .semibold : .regular)
                        .foregroundStyle(isPlaying ? design.resolvedAccentInk.swiftUIColor : design.palette.inkPrimary.swiftUIColor)
                        .lineLimit(1)
                }
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(design.palette.inkSecondary.swiftUIColor)
                        .lineLimit(1)
                }
                if let annotation, !annotation.isEmpty {
                    Text(annotation)
                        .font(.caption2)
                        .foregroundStyle(design.palette.inkTertiary.swiftUIColor)
                        .lineLimit(1)
                }
            }
            .opacity(isDimmed ? 0.55 : 1)

            Spacer(minLength: 0)

            if isDownloaded {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.caption)
                    .foregroundStyle(design.palette.downloadInk.swiftUIColor)
                    .accessibilityHidden(offlineLabel.isEmpty)
                    .accessibilityLabel(offlineLabel)
            }

            if let duration {
                Text(formattedDuration(duration))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(design.palette.inkTertiary.swiftUIColor)
            }

            if Trailing.self != EmptyView.self {
                trailing
            }
        }
        .padding(.vertical, design.density.space2xs)
        .frame(minHeight: max(design.density.controlH, design.density.rowH - design.density.spaceSm * 2))
        .contentShape(Rectangle())
    }

    private func formattedDuration(_ seconds: Int) -> String {
        let clamped = max(0, seconds)
        if clamped >= 3600 {
            return Duration.seconds(clamped).formatted(.time(pattern: .hourMinuteSecond))
        }
        return Duration.seconds(clamped).formatted(.time(pattern: .minuteSecond))
    }
}

public extension MediaRow where Leading == EmptyView, Trailing == EmptyView {
    init(
        title: String,
        subtitle: String = "",
        annotation: String? = nil,
        index: Int? = nil,
        duration: Int? = nil,
        isDownloaded: Bool = false,
        isPlaying: Bool = false,
        isDimmed: Bool = false,
        offlineLabel: String = ""
    ) {
        self.init(
            title: title,
            subtitle: subtitle,
            annotation: annotation,
            index: index,
            duration: duration,
            isDownloaded: isDownloaded,
            isPlaying: isPlaying,
            isDimmed: isDimmed,
            offlineLabel: offlineLabel,
            leading: { EmptyView() },
            trailing: { EmptyView() }
        )
    }
}
#endif
