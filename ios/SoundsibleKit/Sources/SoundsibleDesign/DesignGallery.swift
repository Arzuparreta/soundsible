#if canImport(SwiftUI)
import SwiftUI

/// Every primitive with sample data and no network. The snapshot job renders
/// this view in light, dark, high contrast and the accessibility sizes.
public struct DesignGallery: View {
    @State private var query = ""
    @State private var chip = "all"
    @State private var notifications = true
    private let design = DesignAppearance()

    public init() {}

    private static let samples: [(title: String, subtitle: String)] = [
        ("Midnight City", "M83"), ("Digital Love", "Daft Punk"), ("Teardrop", "Massive Attack"),
        ("Windowlicker", "Aphex Twin"), ("Open Eye Signal", "Jon Hopkins"), ("Roygbiv", "Boards of Canada"),
    ]
    private static let labels = HoldingButtonLabels(unsaved: "Save", streaming: "Download", downloading: "Downloading", owned: "Saved")

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: design.density.space2xl) {
                SectionView(title: "Hero") {
                    EntityHero(
                        kind: "Album",
                        title: "Hurry Up, We're Dreaming",
                        subtitle: "M83",
                        meta: ["2011", "22 tracks", "1 h 14 min"],
                        description: "A double album of widescreen synth-pop, written as one long dream.",
                        artwork: { ArtworkView(key: nil, seed: "hero", cornerRadius: DesignTokens.radiusMd) },
                        actions: {
                            ActionButton("Play", icon: .play, tone: .primary) {}
                            ActionButton("Shuffle", icon: .shuffle) {}
                            IconAction(icon: .heart, label: "Like") {}
                            BookmarkButton(isBookmarked: true, label: "Pinned") {}
                        }
                    )
                }

                SectionView(title: "Rows", note: "rowH, coverSm and controlH tokens") {
                    VStack(spacing: design.density.listGap) {
                        ForEach(Array(Self.samples.prefix(4).enumerated()), id: \.offset) { index, sample in
                            MediaRow(
                                title: sample.title,
                                subtitle: sample.subtitle,
                                duration: 215 + index * 17,
                                isDownloaded: index == 1,
                                isPlaying: index == 0,
                                isDimmed: index == 3,
                                leading: { ArtworkView(key: nil, seed: sample.title).frame(width: design.density.coverSm, height: design.density.coverSm) },
                                trailing: { HoldingButton(state: index == 2 ? .downloading(0.4) : (index == 1 ? .owned : .unsaved), labels: Self.labels, compact: true) {} }
                            )
                        }
                    }
                }

                SectionView(title: "Rail", action: { Chip("See all", isSelected: false, showCheckmark: false) {} }) {
                    Rail(Self.samples, id: \.title) { sample in
                        MediaCard(title: sample.title, subtitle: sample.subtitle, badge: sample.title == "Teardrop" ? "New" : nil) {
                            ArtworkView(key: nil, seed: sample.title, cornerRadius: DesignTokens.radiusMd)
                        }
                    }
                }

                SectionView(title: "Chips and actions") {
                    VStack(alignment: .leading, spacing: design.density.spaceMd) {
                        ChipGroup(
                            label: "Filter",
                            options: [
                                ChipOption(value: "all", label: "All"),
                                ChipOption(value: "songs", label: "Songs", count: 128),
                                ChipOption(value: "albums", label: "Albums", count: 14),
                            ],
                            selection: $chip,
                            axis: .horizontal
                        )
                        ActionBar {
                            ActionButton("Download", icon: .download) {}
                            ActionButton("Delete", icon: .trash, tone: .destructive) {}
                            ActionButton("Loading", isLoading: true) {}
                        }
                        HStack(spacing: design.density.spaceLg) {
                            ProgressRing(progress: 0.65, size: 28, tone: .download, accessibilityLabel: "Downloading")
                            ProgressRing(progress: nil, size: 28)
                            HoldingButton(state: .unsaved, labels: Self.labels, framed: true) {}
                            HoldingButton(state: .owned, labels: Self.labels, framed: true) {}
                            StatusTag("Lossless", tone: .success)
                        }
                    }
                }

                SectionView(title: "Notices") {
                    VStack(spacing: design.density.spaceSm) {
                        Notice(tone: .info, title: "Syncing", message: "Your library is catching up with the server.")
                        Notice(tone: .warning, message: "You are offline. Downloads still play.", actionTitle: "Retry", onAction: {})
                        Notice(tone: .danger, message: "The server could not be reached.", dismissLabel: "Dismiss", onDismiss: {})
                    }
                }

                SectionView(title: "Search and settings") {
                    VStack(alignment: .leading, spacing: design.density.spaceMd) {
                        SearchField(text: $query, prompt: "Search your library", clearLabel: "Clear")
                        VStack(spacing: 0) {
                            SettingsToggleRow("Notifications", subtitle: "Download and sync alerts", icon: .info, isOn: $notifications)
                            SettingsValueRow("Server", value: "soundsible.local", icon: .device)
                            SettingsNavigationRow("Appearance", value: "System", icon: .cover, showsChevron: true)
                        }
                        .padding(.horizontal, design.density.spaceMd)
                        .background(design.palette.bgRaised.swiftUIColor, in: .rect(cornerRadius: DesignTokens.radiusMd))
                    }
                }

                SectionView(title: "Loading, in loaded geometry") {
                    VStack(alignment: .leading, spacing: design.density.spaceLg) {
                        SkeletonHero()
                        VStack(spacing: design.density.listGap) {
                            SkeletonRow()
                            SkeletonRow()
                        }
                        SkeletonRail(count: 4)
                    }
                }

                SectionView(title: "Empty") {
                    EmptyState(icon: .album, title: "No albums yet", message: "Save an album and it shows up here.", actionTitle: "Browse") {}
                }

                SectionView(title: "Icons") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: design.density.spaceSm)], spacing: design.density.spaceSm) {
                        ForEach(SoundsibleIcon.allCases, id: \.self) { icon in
                            IconView(icon, size: design.density.iconLg)
                                .foregroundStyle(design.palette.inkPrimary.swiftUIColor)
                                .frame(width: 44, height: 44)
                        }
                    }
                }
            }
            .padding(.horizontal, design.density.gutter)
            .padding(.vertical, design.density.spaceXl)
        }
        .soundsibleTheme()
    }
}

#Preview("Gallery") {
    DesignGallery()
}
#endif
