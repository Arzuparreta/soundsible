import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct PlaybackQueueView: View {
    @Environment(PlayerModel.self) private var player
    @Environment(OfflineStore.self) private var offline
    @Environment(\.dismiss) private var dismiss

    @State private var remotePlaybackSelection: PlayOnDeviceSelection?
    @State private var isReordering = false

    var body: some View {
        let upcoming = Dictionary(grouping: player.queue.upcoming, by: \.section)
        let sections = queueSections(
            hasRequests: upcoming[.requests] != nil,
            hasCollection: upcoming[.collection] != nil || player.queue.repeatsContext,
            hasRadio: upcoming[.radio] != nil || player.radioSeed != nil,
            supportsAutoplay: player.supportsAutoplay && !player.djActive,
            isMusic: player.queue.current.map { $0.kind != "podcast_episode" } ?? false,
            repeatOff: player.queue.repeatMode == .off
        )

        NavigationStack {
            List {
                if player.djActive {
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
                                        player.clearRequests()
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
            .environment(\.editMode, .constant(isReordering ? .active : .inactive))
            .overlay {
                if !player.djActive && sections.isEmpty {
                    ContentUnavailableView(
                        StationMessages.shell("nowPlaying.queueEmpty"),
                        systemImage: "music.note.list"
                    )
                }
            }
            .navigationTitle(StationMessages.shell("nowPlaying.queue"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !player.djActive && !player.queue.upcoming.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            isReordering.toggle()
                        } label: {
                            Text(isReordering ? StationMessages.native("common.done") : StationMessages.native("queue.reorder"))
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(StationMessages.native("common.done")) { dismiss() }
                }
            }
        }
        .presentationDragIndicator(.visible)
        .playOnDevicePicker($remotePlaybackSelection)
    }

    private var djRouteSection: some View {
        let upcoming = player.queue.upcoming
        return Section {
            if upcoming.isEmpty {
                Text(StationMessages.main("autoMode.mobile.routeEmpty"))
                    .foregroundStyle(.secondary)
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
                    .foregroundStyle(.secondary)
            }
            rows(entries, allowReorder: true)
        } header: {
            HStack {
                Text(title).accessibilityAddTraits(.isHeader)
                Spacer()
                Menu {
                    Button(role: .destructive) {
                        player.removeContext()
                    } label: {
                        Label(message("nowPlaying.contextRemove", name: "name", value: title), systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("\(StationMessages.shell("common.more")): \(title)")
            }
        }
    }

    private func radioSection(_ entries: [QueueOccurrence]) -> some View {
        Section {
            if let seed = player.radioSeed {
                Text(message("nowPlaying.radioBasedOn", name: "title", value: seed.title))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if entries.isEmpty, player.isPlanningRadio {
                    ProgressView().accessibilityLabel(StationMessages.shell("omnibar.findingMore"))
                }
            }
            rows(entries, allowReorder: true)
        } header: {
            sectionHeading("nowPlaying.radioQueue") {
                Button(StationMessages.shell("nowPlaying.stopRadioAction")) {
                    player.stopRadio()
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
        let enabled = player.autoplayEnabled
        let fallback = lastRequest?.item.title ?? player.queue.current?.title
            ?? StationMessages.shell("nowPlaying.contextUntitled")
        let after = lastContext.map { player.queue.contextTitle ?? $0.item.title } ?? fallback
        return Section {
            Text(message(enabled ? "nowPlaying.autoplayAfter" : "nowPlaying.autoplayStops", name: "name", value: after))
                .font(.footnote)
                .foregroundStyle(.secondary)
            if entries.isEmpty, player.isPlanningAutoplay {
                ProgressView().accessibilityLabel(StationMessages.shell("nowPlaying.findingSimilar"))
            }
            rows(entries, allowReorder: true)
        } header: {
            sectionHeading("nowPlaying.autoplay") {
                Button(StationMessages.shell(enabled ? "nowPlaying.turnOff" : "nowPlaying.turnOn")) {
                    player.setAutoplay(!enabled)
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
                .accessibilityAddTraits(.isHeader)
            Spacer()
            control()
        }
    }

    private func rows(_ entries: [QueueOccurrence], allowReorder: Bool, showBridgeBadge: Bool = false) -> some View {
        ForEach(Array(entries.enumerated()), id: \.element.id) { index, occurrence in
            let item = occurrence.item
            HStack {
                Button {
                    player.playUpcoming(occurrence.id)
                } label: {
                    HStack(spacing: 8) {
                        ArtworkMediaRow(
                            title: item.title,
                            subtitle: item.subtitle,
                            artwork: item.artworkURL,
                            duration: item.durationSec,
                            isDownloaded: offline.isAvailableOffline(item)
                        )
                        if showBridgeBadge && occurrence.djRouteKind == .bridge {
                            StatusTag(StationMessages.native("dj.bridge"), tone: .accent)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if !isReordering {
                    Menu {
                        TrackShareAction(item: item)
                        PlayOnDeviceAction(item: item, selection: $remotePlaybackSelection)
                        if allowReorder && index > 0 {
                            Button(StationMessages.shell("musicList.moveUp"), systemImage: "arrow.up") {
                                player.swapUpcoming(occurrence.id, entries[index - 1].id)
                            }
                        }
                        if allowReorder && index + 1 < entries.count {
                            Button(StationMessages.shell("musicList.moveDown"), systemImage: "arrow.down") {
                                player.swapUpcoming(occurrence.id, entries[index + 1].id)
                            }
                        }
                        Button(role: .destructive) {
                            if showBridgeBadge {
                                Task { _ = await player.avoidDjEntry(queueID: occurrence.queueID) }
                            } else {
                                player.removeUpcoming(occurrence.id)
                            }
                        } label: {
                            Label(StationMessages.shell("nowPlaying.removeFromQueue"), systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("\(StationMessages.shell("common.more")): \(item.title)")
                }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                Button(role: .destructive) {
                    if showBridgeBadge {
                        Task { _ = await player.avoidDjEntry(queueID: occurrence.queueID) }
                    } else {
                        player.removeUpcoming(occurrence.id)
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
                _ = player.moveUpcoming(movedID, before: targetBefore)
            }
        }
    }

    private func message(_ key: String, name: String, value: String) -> String {
        StationMessages.text(Message(catalogue: "shell", key: key, params: [name: value]))
    }
}
