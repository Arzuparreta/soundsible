import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

/// Home's Library section: two columns of tiles, as on the web.
struct HomeShortcutsSection: View {
    let title: String
    let shortcuts: [HomeShortcut]
    private let design = DesignAppearance()

    var body: some View {
        SectionView(title: title) {
            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: design.density.spaceSm), GridItem(.flexible())],
                spacing: design.density.spaceSm
            ) {
                ForEach(shortcuts) { shortcut in
                    NavigationLink(value: shortcut.route) {
                        HomeShortcutTile(icon: shortcut.icon, title: shortcut.title, count: shortcut.count)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, design.density.gutter)
    }
}

struct HomeShortcutTile: View {
    let icon: SoundsibleIcon
    let title: String
    var count: Int? = nil
    private let design = DesignAppearance()

    var body: some View {
        HStack(spacing: design.density.spaceSm) {
            IconView(icon, size: design.density.iconLg)
                .foregroundStyle(design.palette.inkSecondary.swiftUIColor)
            Text(title)
                .font(design.font(.body, weight: .semibold))
                .foregroundStyle(design.palette.inkPrimary.swiftUIColor)
                .lineLimit(1)
            Spacer(minLength: 0)
            if let count {
                Text("\(count)")
                    .font(design.font(.caption).monospacedDigit())
                    .foregroundStyle(design.palette.inkTertiary.swiftUIColor)
            }
        }
        .padding(.horizontal, design.density.spaceMd)
        .padding(.vertical, design.density.spaceSm)
        .frame(maxWidth: .infinity, minHeight: design.density.homeShortcutH, alignment: .leading)
        .background(design.palette.bgRaised.swiftUIColor, in: .rect(cornerRadius: DesignTokens.radiusMd))
        .contentShape(.rect(cornerRadius: DesignTokens.radiusMd))
    }
}

/// "Continue from another device": the banner without its playback wiring.
struct ResumeBannerView: View {
    let deviceName: String
    let trackTitle: String
    let artist: String
    let onResume: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        NoticeBanner(
            tone: .accent,
            title: StationMessages.shell("resumeBanner.fromDevice", params: ["device": deviceName]),
            message: "\(trackTitle) · \(artist)",
            actionTitle: StationMessages.shell("resumeBanner.resume"),
            onAction: onResume,
            dismissLabel: StationMessages.shell("resumeBanner.no"),
            onDismiss: onDismiss
        )
    }
}

struct ResumeBannerCard: View {
    @Environment(PlaybackController.self) private var player
    let candidate: ResumeBannerCandidate

    var body: some View {
        ResumeBannerView(
            deviceName: candidate.deviceName,
            trackTitle: candidate.trackTitle,
            artist: candidate.artist,
            onResume: { Task { await player.remote.transferHere(from: candidate.deviceID) } },
            onDismiss: { player.remote.dismissResumeBanner(candidate) }
        )
    }
}
