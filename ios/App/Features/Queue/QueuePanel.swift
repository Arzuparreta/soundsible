import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

/// The queue as a panel inside Now Playing: requests, the context, Radio and
/// autoplay, or the DJ route while a session runs.
struct QueuePanel: View {
    @Environment(PlaybackController.self) private var player
    @Environment(OfflineStore.self) private var offline
    @State private var remotePlaybackSelection: PlayOnDeviceSelection?
    @State private var isReordering = false
    @State private var djError: String?
    private let design = DesignAppearance()

    var body: some View {
        let upcoming = Dictionary(grouping: player.queue.upcoming, by: \.section)
        let sections = queueSections(
            hasRequests: upcoming[.requests] != nil,
            hasCollection: upcoming[.collection] != nil || player.queue.repeatsContext,
            hasRadio: upcoming[.radio] != nil || player.radio.seed != nil,
            supportsAutoplay: player.autoplay.isSupported && !player.dj.isActive,
            isMusic: player.queue.current.map { $0.kind != "podcast_episode" } ?? false,
            repeatOff: player.queue.repeatMode == .off
        )

        VStack(spacing: 0) {
            panelHeader(canReorder: !player.dj.isActive && !player.queue.upcoming.isEmpty)
            if let djError {
                NoticeBanner(tone: .danger, message: djError)
                    .padding(.horizontal, design.density.spaceXl)
                    .padding(.vertical, design.density.spaceXs)
            }
            List {
                if player.dj.isActive {
                    djRouteSection
                } else {
                    ForEach(sections, id: \.self) { section in
                        switch section {
                        case .requests:
                            Section {
                                rows(upcoming[.requests] ?? [], allowReorder: true)
                            } header: {
                                sectionHeading("nowPlaying.manualQueue") {
                                    Button(StationMessages.shell("nowPlaying.clearRequestsAction"), role: .destructive) {
                                        player.upcoming.clearRequests()
                                    }
                                    .accessibilityLabel(StationMessages.shell("nowPlaying.clearManualQueue"))
                                }
                            }
                        case .collection:
                            contextSection(upcoming[.collection] ?? [])
                        case .radio:
                            radioSection(upcoming[.radio] ?? [])
                        case .autoplay:
                            autoplaySection(
                                upcoming[.autoplay] ?? [],
                                lastContext: upcoming[.collection]?.last,
                                lastRequest: upcoming[.requests]?.last
                            )
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 0)
            .listSectionSpacing(.compact)
            .environment(\.editMode, .constant(isReordering ? .active : .inactive))
            .overlay {
                if !player.dj.isActive && sections.isEmpty {
                    EmptyState(icon: .queueList, title: StationMessages.shell("nowPlaying.queueEmpty"))
                }
            }
        }
        .playOnDevicePicker($remotePlaybackSelection)
    }

    private func panelHeader(canReorder: Bool) -> some View {
        HStack {
            Text(StationMessages.shell("nowPlaying.queue"))
                .font(design.font(.h2))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if canReorder {
                Button {
                    isReordering.toggle()
                } label: {
                    Text(isReordering ? StationMessages.native("common.done") : StationMessages.native("queue.reorder"))
                        .font(design.font(.label, weight: .semibold))
                        .foregroundStyle(design.resolvedAccentInk.swiftUIColor)
                        .frame(minHeight: 44)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, design.density.spaceXl)
        .padding(.top, design.density.spaceSm)
    }

    private var djRouteSection: some View {
        let upcoming = player.queue.upcoming
        return Section {
            if upcoming.isEmpty {
                Text(player.dj.session.phase == .exhausted
                    ? StationMessages.shell("autoMode.route.exhausted")
                    : StationMessages.main("autoMode.mobile.routeEmpty"))
                    .font(design.font(.label))
                    .foregroundStyle(design.palette.inkSecondary.swiftUIColor)
                    .listRowBackground(Color.clear)
            } else {
                rows(upcoming, allowReorder: false, showBridgeBadge: true)
            }
        } header: {
            sectionHeading("main.autoMode.dj.route") {
                EmptyView()
            }
        }
    }

    private func contextSection(_ entries: [QueueOccurrence]) -> some View {
        let title = player.queue.contextTitle ?? StationMessages.shell("nowPlaying.contextUntitled")
        return Section {
            if entries.isEmpty {
                Text(StationMessages.shell("nowPlaying.contextNoUpcoming"))
                    .font(design.font(.label))
                    .foregroundStyle(design.palette.inkSecondary.swiftUIColor)
                    .listRowBackground(Color.clear)
            }
            rows(entries, allowReorder: true)
        } header: {
            HStack {
                Text(title)
                    .font(design.font(.label, weight: .semibold))
                    .foregroundStyle(design.palette.inkSecondary.swiftUIColor)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Menu {
                    Button(role: .destructive) {
                        player.upcoming.removeContext()
                    } label: {
                        Label(StationMessages.shell("nowPlaying.contextRemove", params: ["name": title]), systemImage: "trash")
                    }
                } label: {
                    IconView(.more, size: design.density.iconMd)
                        .foregroundStyle(design.palette.inkSecondary.swiftUIColor)
                }
                .accessibilityLabel("\(StationMessages.shell("common.more")): \(title)")
            }
        }
    }

    private func radioSection(_ entries: [QueueOccurrence]) -> some View {
        Section {
            if let seed = player.radio.seed {
                Text(StationMessages.shell("nowPlaying.radioBasedOn", params: ["title": seed.title]))
                    .font(design.font(.caption))
                    .foregroundStyle(design.palette.inkSecondary.swiftUIColor)
                    .listRowBackground(Color.clear)
                if entries.isEmpty, player.radio.isPlanning {
                    ProgressView().accessibilityLabel(StationMessages.shell("omnibar.findingMore"))
                }
            }
            rows(entries, allowReorder: true)
        } header: {
            sectionHeading("nowPlaying.radioQueue") {
                Button(StationMessages.shell("nowPlaying.stopRadioAction")) {
                    player.radio.stop()
                }
                .accessibilityLabel(StationMessages.shell("nowPlaying.stopRadio"))
            }
        }
    }

    private func autoplaySection(
        _ entries: [QueueOccurrence],
        lastContext: QueueOccurrence?,
        lastRequest: QueueOccurrence?
    ) -> some View {
        let enabled = player.autoplay.isEnabled
        let fallback = lastRequest?.item.title ?? player.queue.current?.title
            ?? StationMessages.shell("nowPlaying.contextUntitled")
        let after = lastContext.map { player.queue.contextTitle ?? $0.item.title } ?? fallback
        return Section {
            Text(StationMessages.shell(enabled ? "nowPlaying.autoplayAfter" : "nowPlaying.autoplayStops", params: ["name": after]))
                .font(design.font(.caption))
                .foregroundStyle(design.palette.inkSecondary.swiftUIColor)
                .listRowBackground(Color.clear)
            if entries.isEmpty, player.autoplay.isPlanning {
                ProgressView().accessibilityLabel(StationMessages.shell("nowPlaying.findingSimilar"))
            }
            rows(entries, allowReorder: true)
        } header: {
            sectionHeading("nowPlaying.autoplay") {
                Button(StationMessages.shell(enabled ? "nowPlaying.turnOff" : "nowPlaying.turnOn")) {
                    player.autoplay.setEnabled(!enabled)
                }
                .accessibilityLabel(StationMessages.shell(
                    enabled ? "nowPlaying.autoplayTurnOff" : "nowPlaying.autoplayTurnOn"
                ))
            }
        }
    }

    private func sectionHeading<Control: View>(_ key: String, @ViewBuilder control: () -> Control) -> some View {
        let resolved = key.hasPrefix("main.") || key.hasPrefix("shell.") || key.hasPrefix("native.")
            ? key : "shell.\(key)"
        return HStack {
            Text(StationMessages.localized(resolved))
                .font(design.font(.label, weight: .semibold))
                .foregroundStyle(design.palette.inkSecondary.swiftUIColor)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            control()
                .font(design.font(.label, weight: .semibold))
                .foregroundStyle(design.resolvedAccentInk.swiftUIColor)
        }
        .textCase(nil)
    }

    private func rows(_ entries: [QueueOccurrence], allowReorder: Bool, showBridgeBadge: Bool = false) -> some View {
        ForEach(Array(entries.enumerated()), id: \.element.id) { index, occurrence in
            let item = occurrence.item
            HStack {
                Button {
                    player.upcoming.play(occurrence.id)
                } label: {
                    ArtworkMediaRow(
                        title: item.title,
                        subtitle: item.subtitle,
                        artwork: item.artworkURL,
                        duration: item.durationSec,
                        isDownloaded: offline.isAvailableOffline(item)
                    ) {
                        if showBridgeBadge && occurrence.djRouteKind == .bridge {
                            StatusTag(StationMessages.native("dj.bridge"), tone: .accent)
                        }
                    }
                }
                .buttonStyle(.plain)

                if !isReordering {
                    RowOverflowMenu(itemTitle: item.title) {
                        TrackOfflineMenuAction(item: item)
                        TrackShareAction(item: item)
                        PlayOnDeviceAction(item: item, selection: $remotePlaybackSelection)
                        DjTrackActions(item: item, onError: { djError = $0 })
                        if allowReorder && index > 0 {
                            Button(StationMessages.shell("musicList.moveUp"), systemImage: "arrow.up") {
                                player.upcoming.swap(occurrence.id, entries[index - 1].id)
                            }
                        }
                        if allowReorder && index + 1 < entries.count {
                            Button(StationMessages.shell("musicList.moveDown"), systemImage: "arrow.down") {
                                player.upcoming.swap(occurrence.id, entries[index + 1].id)
                            }
                        }
                        Button(role: .destructive) {
                            if showBridgeBadge {
                                Task { _ = await player.dj.route.avoid(queueID: occurrence.queueID) }
                            } else {
                                player.upcoming.remove(occurrence.id)
                            }
                        } label: {
                            Label(StationMessages.shell("nowPlaying.removeFromQueue"), systemImage: "trash")
                        }
                    }
                }
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 4, trailing: 12))
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                Button(role: .destructive) {
                    if showBridgeBadge {
                        Task { _ = await player.dj.route.avoid(queueID: occurrence.queueID) }
                    } else {
                        player.upcoming.remove(occurrence.id)
                    }
                } label: {
                    Label(StationMessages.shell("nowPlaying.removeFromQueue"), systemImage: "trash")
                }
            }
        }
        .onMove { offsets, destination in
            guard allowReorder, let fromIndex = offsets.first, entries.indices.contains(fromIndex) else { return }
            let movedID = entries[fromIndex].id
            let targetBefore: UUID? = destination < entries.count ? entries[destination].id : nil
            if targetBefore != movedID {
                _ = player.upcoming.move(movedID, before: targetBefore)
            }
        }
    }
}
