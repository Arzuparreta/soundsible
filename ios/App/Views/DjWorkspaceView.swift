import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct DjWorkspaceView: View {
    @Environment(AppModel.self) private var model
    @Environment(PlayerModel.self) private var player

    @State private var showsSourcePicker = false
    @State private var sourceError: String?

    var body: some View {
        List {
            if let error = player.djError ?? sourceError {
                Section {
                    NoticeBanner(tone: .danger, message: error)
                }
            }

            if player.djSession.isActive {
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
                    if player.djSession.isActive {
                        try await player.addDjSource(tracks: tracks, label: label)
                    } else {
                        try await player.startDj(tracks: tracks, label: label)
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
                                try await player.startDjFromCurrent()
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
                if player.djSession.transitionPhase == .mixing {
                    StatusTag(StationMessages.main("autoMode.route.mixPending"), tone: .accent, systemImage: "waveform")
                }
            }

            Toggle(
                StationMessages.native("dj.mixing"),
                isOn: Binding(
                    get: { player.djSession.mixing },
                    set: { player.setDjMixing($0) }
                )
            )

            if player.djSession.phase == .degraded || player.djSession.phase == .exhausted {
                Button {
                    Task { await player.repairDjRoute() }
                } label: {
                    Label(StationMessages.native("dj.repair"), systemImage: "wrench.and.screwdriver")
                }
                .disabled(player.djSession.repairInFlight)
            }

            Button(role: .destructive) {
                player.stopDj()
            } label: {
                Label(StationMessages.native("dj.stop"), systemImage: "stop.circle")
            }
        } header: {
            Text(StationMessages.main("autoMode.panel.booth"))
        }
    }

    private var sourcesSection: some View {
        Section {
            ForEach(player.djSession.sources) { source in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(source.label)
                            .font(.body.weight(.medium))
                        Text("\(source.tracks.count)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if player.djSession.sources.count > 1 {
                        Button(role: .destructive) {
                            Task {
                                do { try await player.removeDjSource(id: source.id) }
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
        let route = player.djSession.route
        let editableFrom = player.djSession.editableFromIndex
        let currentIdx = player.djSession.currentIndex
        return Section {
            if route.isEmpty {
                Text(StationMessages.main("autoMode.mobile.routeEmpty"))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(route.enumerated()), id: \.element.queueID) { idx, entry in
                    let isCurrent = entry.queueID == player.djSession.currentQueueID
                    let isPast = currentIdx >= 0 && idx < currentIdx
                    HStack(spacing: 10) {
                        MediaArtwork(path: entry.item.artworkURL, tier: .thumbnail, seed: entry.item.title)
                            .frame(width: 40, height: 40)
                            .clipShape(.rect(cornerRadius: DesignTokens.radiusSm))
                            .opacity(isPast ? 0.5 : 1)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(entry.item.title)
                                    .font(.subheadline.weight(isCurrent ? .bold : .medium))
                                    .foregroundStyle(isCurrent ? Color.accentColor : (isPast ? .secondary : .primary))
                                    .lineLimit(1)
                                if entry.kind == .bridge {
                                    StatusTag(StationMessages.native("dj.bridge"), tone: .accent)
                                }
                            }
                            Text(entry.item.artist)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            if let reason = entry.reason, !reason.isEmpty {
                                Text(reason)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                            }
                        }

                        Spacer(minLength: 0)

                        if idx >= editableFrom {
                            Menu {
                                Button {
                                    _ = player.promoteDjEntry(queueID: entry.queueID)
                                } label: {
                                    Label(StationMessages.native("dj.promote"), systemImage: "arrow.up.to.line")
                                }
                                Button(role: .destructive) {
                                    Task { _ = await player.avoidDjEntry(queueID: entry.queueID) }
                                } label: {
                                    Label(StationMessages.main("autoMode.route.remove"), systemImage: "minus.circle")
                                }
                            } label: {
                                Image(systemName: "ellipsis")
                                    .frame(width: 36, height: 36)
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
        switch player.djSession.phase {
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

    let onSelect: @MainActor ([CarItem], String) async -> Void
    @State private var busy = false

    var body: some View {
        NavigationStack {
            List {
                if let playlists = model.collection?.playlists, !playlists.isEmpty {
                    Section(StationMessages.main("library.playlists")) {
                        ForEach(playlists, id: \.ref) { playlist in
                            let tracks = model.collection?.items(for: playlist.ref).items ?? []
                            Button {
                                pick(tracks: tracks, label: playlist.name)
                            } label: {
                                HStack {
                                    MediaArtwork(path: model.collection?.playlistArtwork(playlist), tier: .thumbnail, seed: playlist.name)
                                        .frame(width: 40, height: 40)
                                        .clipShape(.rect(cornerRadius: DesignTokens.radiusSm))
                                    VStack(alignment: .leading) {
                                        Text(playlist.name)
                                        Text("\(tracks.count)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .disabled(tracks.isEmpty || busy)
                        }
                    }
                }

                if let albums = model.collection?.items(for: "albums").items, !albums.isEmpty {
                    Section(StationMessages.main("library.albums")) {
                        ForEach(albums.prefix(40), id: \.id) { album in
                            let tracks = model.collection?.items(for: album.id).items ?? []
                            Button {
                                pick(tracks: tracks, label: album.title)
                            } label: {
                                HStack {
                                    MediaArtwork(path: album.artworkURL, tier: .thumbnail, seed: album.title)
                                        .frame(width: 40, height: 40)
                                        .clipShape(.rect(cornerRadius: DesignTokens.radiusSm))
                                    VStack(alignment: .leading) {
                                        Text(album.title)
                                        Text(album.artist)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .disabled(tracks.isEmpty || busy)
                        }
                    }
                }

                if let allSongs = model.collection?.items(for: "all-tracks").items, !allSongs.isEmpty {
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

    private func pick(tracks: [CarItem], label: String) {
        guard !busy else { return }
        busy = true
        Task {
            await onSelect(tracks, label)
            busy = false
            dismiss()
        }
    }
}
