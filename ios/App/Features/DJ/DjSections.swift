import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

/// The booth card: now and next, the mix status, mixing, repair and ending
/// the session.
struct DjBoothCard: View {
    @Environment(PlaybackController.self) private var player
    private let design = DesignAppearance()

    var body: some View {
        let session = player.dj.session
        let booth = DjBooth(session: session)
        VStack(alignment: .leading, spacing: design.density.spaceMd) {
            HStack {
                statusTag(session.phase)
                Spacer()
                if booth.isMixing {
                    StatusTag(StationMessages.main("autoMode.route.mixPending"), tone: .accent, systemImage: "waveform")
                }
            }

            if let now = booth.now {
                boothRow(StationMessages.shell("nowPlaying.playing"), entry: now, isPlaying: true)
            }
            if let next = booth.next {
                boothRow(StationMessages.shell("nowPlaying.queue"), entry: next, isPlaying: false)
            }

            Toggle(
                StationMessages.native("dj.mixing"),
                isOn: Binding(
                    get: { player.dj.session.mixing },
                    set: { player.dj.setMixing($0) }
                )
            )
            .font(design.font(.label, weight: .semibold))

            if session.phase == .exhausted {
                Text(StationMessages.shell("autoMode.route.exhausted"))
                    .font(design.font(.label))
                    .foregroundStyle(design.palette.inkSecondary.swiftUIColor)
            }

            HStack(spacing: design.density.spaceSm) {
                if session.phase == .exhausted {
                    ActionButton(StationMessages.shell("common.retry"), systemImage: "arrow.clockwise", isLoading: session.pendingDirection) {
                        Task { await player.dj.route.retryPlan() }
                    }
                } else if session.phase == .degraded {
                    ActionButton(StationMessages.native("dj.repair"), systemImage: "wrench.and.screwdriver", isLoading: session.repairInFlight) {
                        Task { await player.dj.route.repair() }
                    }
                }
                ActionButton(StationMessages.native("dj.stop"), icon: .close) {
                    player.dj.stop()
                }
            }
        }
        .padding(design.density.spaceMd)
        .background(design.palette.bgRaised.swiftUIColor, in: .rect(cornerRadius: DesignTokens.radiusMd))
        .overlay {
            RoundedRectangle(cornerRadius: DesignTokens.radiusMd)
                .stroke(design.palette.hairline.swiftUIColor, lineWidth: 1)
        }
    }

    private func boothRow(_ label: String, entry: DjRouteEntry, isPlaying: Bool) -> some View {
        VStack(alignment: .leading, spacing: design.density.space2xs) {
            Text(label)
                .font(design.font(.tiny, weight: .semibold))
                .foregroundStyle(design.palette.inkTertiary.swiftUIColor)
                .textCase(.uppercase)
            ArtworkMediaRow(
                title: entry.item.title,
                subtitle: entry.item.artist,
                annotation: isPlaying ? nil : entry.reason,
                artwork: entry.item.artworkURL,
                artworkSize: 44,
                isPlaying: isPlaying
            ) {
                if entry.kind == .bridge {
                    StatusTag(StationMessages.native("dj.bridge"), tone: .accent)
                }
            }
        }
    }

    @ViewBuilder
    private func statusTag(_ phase: DjPhase) -> some View {
        switch phase {
        case .idle:
            StatusTag(StationMessages.native("nav.dj"), tone: .neutral)
        case .starting:
            StatusTag(StationMessages.main("autoMode.route.preparing"), tone: .info, systemImage: "hourglass")
        case .ready:
            StatusTag(StationMessages.native("nav.dj"), tone: .success, systemImage: "wand.and.stars")
        case .degraded:
            StatusTag(StationMessages.main("autoMode.route.fixHint"), tone: .warning, systemImage: "exclamationmark.triangle")
        case .repairing:
            StatusTag(StationMessages.main("autoMode.route.fixing"), tone: .info, systemImage: "arrow.trianglehead.2.clockwise")
        case .exhausted:
            StatusTag(StationMessages.native("nav.dj"), tone: .neutral, systemImage: "wand.and.stars")
        }
    }
}

/// What the session says needs attention: an error, or a route that wants repair.
struct DjNotice: View {
    let model: DjWorkspaceModel
    @Environment(PlaybackController.self) private var player

    var body: some View {
        if let message = player.dj.lastError ?? model.sourceError {
            NoticeBanner(tone: .danger, message: message)
        } else if player.dj.session.phase == .degraded, !player.dj.session.repairInFlight {
            NoticeBanner(
                tone: .warning,
                message: StationMessages.main("autoMode.route.fixHint"),
                actionTitle: StationMessages.native("dj.repair"),
                onAction: { Task { await player.dj.route.repair() } }
            )
        }
    }
}

/// The references the route is planned from.
struct DjReferencesSection: View {
    @Bindable var model: DjWorkspaceModel
    @Environment(PlaybackController.self) private var player
    private let design = DesignAppearance()

    var body: some View {
        let sources = player.dj.session.sources
        SectionView(title: StationMessages.main("autoMode.source.title")) {
            VStack(spacing: 0) {
                ForEach(sources) { source in
                    HStack(spacing: design.density.spaceMd) {
                        VStack(alignment: .leading, spacing: design.density.space2xs) {
                            Text(source.label)
                                .font(design.font(.body, weight: .medium))
                                .lineLimit(1)
                            Text("\(source.tracks.count)")
                                .font(design.font(.caption).monospacedDigit())
                                .foregroundStyle(design.palette.inkSecondary.swiftUIColor)
                        }
                        Spacer(minLength: 0)
                        if sources.count > 1 {
                            Button {
                                model.remove(source: source.id, player: player)
                            } label: {
                                IconView(.trash, size: design.density.iconMd)
                                    .foregroundStyle(design.palette.inkSecondary.swiftUIColor)
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(StationMessages.main("autoMode.source.remove", params: ["title": source.label]))
                        }
                    }
                    .frame(minHeight: design.theme.rowHeight)
                }
                HStack {
                    ActionButton(StationMessages.native("dj.addSource"), icon: .plus) {
                        model.showsSourcePicker = true
                    }
                    Spacer(minLength: 0)
                }
                .padding(.top, design.density.spaceXs)
            }
        }
    }
}

/// The planned route, with promote and remove on the entries that can still change.
struct DjRouteSection: View {
    @Environment(PlaybackController.self) private var player
    private let design = DesignAppearance()

    var body: some View {
        let session = player.dj.session
        let route = session.route
        let editableFrom = session.editableFromIndex
        let currentIndex = session.currentIndex
        SectionView(title: StationMessages.main("autoMode.dj.route")) {
            if route.isEmpty {
                Text(session.phase == .exhausted
                    ? StationMessages.shell("autoMode.route.exhausted")
                    : StationMessages.main("autoMode.mobile.routeEmpty"))
                    .font(design.font(.label))
                    .foregroundStyle(design.palette.inkSecondary.swiftUIColor)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(route.enumerated()), id: \.element.queueID) { index, entry in
                        let isCurrent = entry.queueID == session.currentQueueID
                        let isPast = currentIndex >= 0 && index < currentIndex
                        HStack(spacing: design.density.spaceSm) {
                            ArtworkMediaRow(
                                title: entry.item.title,
                                subtitle: entry.item.artist,
                                annotation: entry.reason,
                                artwork: entry.item.artworkURL,
                                artworkSize: 40,
                                isPlaying: isCurrent,
                                isDimmed: isPast
                            ) {
                                if entry.kind == .bridge {
                                    StatusTag(StationMessages.native("dj.bridge"), tone: .accent)
                                }
                            }

                            if index >= editableFrom {
                                RowOverflowMenu(itemTitle: entry.item.title) {
                                    Button {
                                        _ = player.dj.route.promote(queueID: entry.queueID)
                                    } label: {
                                        Label(StationMessages.native("dj.promote"), systemImage: "arrow.up.to.line")
                                    }
                                    Button(role: .destructive) {
                                        Task { _ = await player.dj.route.avoid(queueID: entry.queueID) }
                                    } label: {
                                        Label(StationMessages.main("autoMode.route.remove"), systemImage: "minus.circle")
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

/// The DJ start state: what a session is, and the two ways to begin one.
struct DjStartSection: View {
    @Bindable var model: DjWorkspaceModel
    @Environment(PlaybackController.self) private var player
    private let design = DesignAppearance()

    var body: some View {
        VStack(alignment: .leading, spacing: design.density.spaceMd) {
            Text(StationMessages.main("autoMode.startDjHint"))
                .font(design.font(.label))
                .foregroundStyle(design.palette.inkSecondary.swiftUIColor)

            ActionBar {
                if let current = player.current, !player.isPodcast {
                    ActionButton(
                        StationMessages.main("musicExplorer.startDjFromCurrent"),
                        systemImage: "wand.and.stars",
                        tone: .primary
                    ) {
                        model.startFromCurrent(player)
                    }
                    .accessibilityHint(current.title)
                }
                ActionButton(StationMessages.native("dj.addSource"), icon: .plus) {
                    model.showsSourcePicker = true
                }
            }

            Text(StationMessages.native("dj.noSources"))
                .font(design.font(.caption))
                .foregroundStyle(design.palette.inkTertiary.swiftUIColor)
        }
    }
}
