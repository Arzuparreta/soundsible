import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct DjWorkspaceView: View {
    @Environment(AppModel.self) private var model
    @Environment(PlaybackController.self) private var player

    @State private var showsSourcePicker = false
    @State private var sourceError: String?

    var body: some View {
        List {
            FormNoticeSection(message: player.dj.lastError ?? sourceError)

            if player.dj.session.isActive {
                statusSection
                sourcesSection
                routeSection
            } else {
                startSection
            }
        }
        .navigationTitle(StationMessages.native("nav.dj"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showsSourcePicker) {
            DjSourcePickerSheet { tracks, label in
                do {
                    if player.dj.session.isActive {
                        try await player.dj.addSource(tracks: tracks, label: label)
                    } else {
                        try await player.dj.start(tracks: tracks, label: label)
                    }
                    sourceError = nil
                } catch {
                    sourceError = error.localizedDescription
                }
            }
        }
    }

    private var startSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                Text(StationMessages.main("autoMode.startDjHint"))
                    .foregroundStyle(.secondary)
                    .font(.callout)

                if let current = player.current, !player.isPodcast {
                    ActionButton(
                        StationMessages.main("musicExplorer.startDjFromCurrent"),
                        systemImage: "wand.and.stars",
                        tone: .primary
                    ) {
                        Task {
                            do {
                                try await player.dj.startFromCurrent()
                                sourceError = nil
                            } catch {
                                sourceError = error.localizedDescription
                            }
                        }
                    }
                    .accessibilityHint(current.title)
                }

                ActionButton(StationMessages.native("dj.addSource"), systemImage: "plus") {
                    showsSourcePicker = true
                }
            }
            .padding(.vertical, 6)
        } footer: {
            Text(StationMessages.native("dj.noSources"))
        }
    }

    private var statusSection: some View {
        Section {
            HStack {
                statusBadge
                Spacer()
                if player.dj.session.transitionPhase == .mixing {
                    StatusTag(StationMessages.main("autoMode.route.mixPending"), tone: .accent, systemImage: "waveform")
                }
            }

            Toggle(
                StationMessages.native("dj.mixing"),
                isOn: Binding(
                    get: { player.dj.session.mixing },
                    set: { player.dj.setMixing($0) }
                )
            )

            if player.dj.session.phase == .degraded || player.dj.session.phase == .exhausted {
                Button {
                    Task { await player.dj.route.repair() }
                } label: {
                    Label(StationMessages.native("dj.repair"), systemImage: "wrench.and.screwdriver")
                }
                .disabled(player.dj.session.repairInFlight)
            }

            Button(role: .destructive) {
                player.dj.stop()
            } label: {
                Label(StationMessages.native("dj.stop"), systemImage: "stop.circle")
            }
        } header: {
            Text(StationMessages.main("autoMode.panel.booth"))
        }
    }

    private var sourcesSection: some View {
        Section {
            ForEach(player.dj.session.sources) { source in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(source.label)
                            .font(.body.weight(.medium))
                        Text("\(source.tracks.count)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if player.dj.session.sources.count > 1 {
                        Button(role: .destructive) {
                            Task {
                                do { try await player.dj.removeSource(id: source.id) }
                                catch { sourceError = error.localizedDescription }
                            }
                        } label: {
                            Image(systemName: "trash")
                        }
                        .accessibilityLabel(StationMessages.main("autoMode.source.remove", params: ["title": source.label]))
                    }
                }
            }
            Button {
                showsSourcePicker = true
            } label: {
                Label(StationMessages.native("dj.addSource"), systemImage: "plus.circle")
            }
        } header: {
            Text(StationMessages.main("autoMode.source.title"))
        }
    }

    private var routeSection: some View {
        let route = player.dj.session.route
        let editableFrom = player.dj.session.editableFromIndex
        let currentIdx = player.dj.session.currentIndex
        return Section {
            if route.isEmpty {
                Text(StationMessages.main("autoMode.mobile.routeEmpty"))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(route.enumerated()), id: \.element.queueID) { idx, entry in
                    let isCurrent = entry.queueID == player.dj.session.currentQueueID
                    let isPast = currentIdx >= 0 && idx < currentIdx
                    HStack(spacing: 8) {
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

                        if idx >= editableFrom {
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
        } header: {
            Text(StationMessages.main("autoMode.dj.route"))
        }
    }

    private var statusBadge: some View {
        switch player.dj.session.phase {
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
            StatusTag(StationMessages.main("autoMode.mobile.routeEmpty"), tone: .danger)
        }
    }
}

private struct DjSourcePickerSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let onSelect: @MainActor ([PlayableItem], String) async -> Void
    @State private var busy = false

    var body: some View {
        NavigationStack {
            List {
                if let playlists = model.collectionStore.collection?.playlists, !playlists.isEmpty {
                    Section(StationMessages.main("library.playlists")) {
                        ForEach(playlists, id: \.ref) { playlist in
                            let tracks = model.collectionStore.collection?.items(for: playlist.ref).items ?? []
                            Button {
                                pick(tracks: tracks, label: playlist.name)
                            } label: {
                                ArtworkMediaRow(
                                    title: playlist.name,
                                    subtitle: "\(tracks.count)",
                                    artwork: model.collectionStore.collection?.playlistArtwork(playlist),
                                    artworkSize: 40
                                )
                            }
                            .disabled(tracks.isEmpty || busy)
                        }
                    }
                }

                if let albums = model.collectionStore.collection?.items(in: .albums).items, !albums.isEmpty {
                    Section(StationMessages.main("library.albums")) {
                        ForEach(albums.prefix(40), id: \.id) { album in
                            let tracks = model.collectionStore.collection?.items(for: album.id).items ?? []
                            Button {
                                pick(tracks: tracks, label: album.title)
                            } label: {
                                ArtworkMediaRow(
                                    title: album.title,
                                    subtitle: album.artist,
                                    artwork: album.artworkURL,
                                    artworkSize: 40
                                )
                            }
                            .disabled(tracks.isEmpty || busy)
                        }
                    }
                }

                if let allSongs = model.collectionStore.collection?.items(in: .allTracks).items, !allSongs.isEmpty {
                    Section(StationMessages.main("library.songs")) {
                        Button(StationMessages.main("library.songs")) {
                            pick(tracks: Array(allSongs.prefix(100)), label: StationMessages.main("library.songs"))
                        }
                        .disabled(busy)
                    }
                }
            }
            .navigationTitle(StationMessages.native("dj.addSource"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(StationMessages.shell("common.cancel")) { dismiss() }
                        .disabled(busy)
                }
            }
        }
    }

    private func pick(tracks: [PlayableItem], label: String) {
        guard !busy else { return }
        busy = true
        Task {
            await onSelect(tracks, label)
            busy = false
            dismiss()
        }
    }
}
