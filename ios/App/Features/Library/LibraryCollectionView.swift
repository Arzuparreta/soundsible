import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

/// One collection of the library: songs, albums, artists, playlists,
/// favourites, bookmarks, downloads, a playlist.
struct LibraryCollectionView: View {
    @Bindable var model: LibraryModel

    @Environment(HapticsService.self) private var haptics
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss

    private struct PlaylistEditTarget: Identifiable {
        let playlist: SyncPlaylist
        var id: String { playlist.ref }
    }

    @State private var interactions = PageInteractionController()
    @State private var editingPlaylist: PlaylistEditTarget?
    @State private var reorderingPlaylists = false
    @State private var decodeBudget = ArtworkDecodeBudget(limit: 6)
    private let design = DesignAppearance()

    var body: some View {
        let projection = model.projection(locale: locale)
        Group {
            if model.isLoadingCollection {
                loadingView
            } else if model.showsGrid {
                gridView(projection)
            } else {
                listView(projection)
            }
        }
        .soundsibleCanvas()
        .navigationTitle(model.resolvedTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                LibraryToolbarItems(
                    model: model,
                    projection: projection,
                    controls: interactions.collectionControls,
                    onEditPlaylist: { editingPlaylist = PlaylistEditTarget(playlist: $0) },
                    onReorderPlaylists: { reorderingPlaylists = true },
                    onDeleted: { dismiss() }
                )
            }
        }
        .pageInteractions(interactions)
        .background {
            Color.clear.sheet(item: $editingPlaylist) { target in
                PlaylistTracksEditorSheet(playlist: target.playlist, controls: interactions.collectionControls)
            }
        }
        .background {
            Color.clear.sheet(isPresented: $reorderingPlaylists) {
                PlaylistOrderEditorSheet(controls: interactions.collectionControls)
            }
        }
        .onChange(of: model.pairingGeneration) { _, _ in
            model.selection.exit()
        }
        .refreshable { await model.refresh() }
        .searchable(
            text: $model.filterText,
            prompt: Text(model.filter != nil ? StationMessages.main("library.filterCollection") : StationMessages.native("nav.search"))
        )
        .artworkDecodeBudget(decodeBudget)
    }

    // MARK: - Layouts

    private var loadingView: some View {
        ScrollView {
            SkeletonSection(
                layout: model.showsGrid ? .grid(count: 12, round: model.activeID == CollectionSection.artists.rawValue) : .rows(count: 10),
                showHeader: false,
                loadingLabel: StationMessages.shell("common.loading")
            )
            .padding(.horizontal, design.density.gutter)
            .padding(.vertical, design.density.spaceMd)
        }
    }

    private func listView(_ projection: LibraryProjection) -> some View {
        List {
            header(projection)
            if projection.rows.isEmpty {
                emptyView.libraryListRow()
            } else {
                ForEach(projection.rows) { row in
                    rowView(for: row.item, at: row.playbackIndex, list: projection.playbackList)
                        .libraryListRow()
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private func gridView(_ projection: LibraryProjection) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: design.density.spaceMd) {
                header(projection).padding(.horizontal, design.density.gutter)
                if projection.rows.isEmpty {
                    emptyView
                } else {
                    LibraryBrowseGrid(
                        rows: projection.rows,
                        round: model.activeID == CollectionSection.artists.rawValue,
                        destination: { model.destination(for: $0) },
                        title: { model.browsableTitle($0) }
                    )
                }
            }
            .padding(.vertical, design.density.spaceMd)
        }
    }

    // MARK: - Header

    private var failureView: some View {
        VStack(spacing: design.density.spaceSm) {
            if model.requiresStationUpdate { StationUpdateBanner() }
            if let message = model.collectionFailure { NoticeBanner(tone: .warning, message: message) }
        }
    }

    @ViewBuilder
    private func header(_ projection: LibraryProjection) -> some View {
        if model.requiresStationUpdate || model.collectionFailure != nil {
            failureView.libraryListRow()
        }
        if !model.selection.isActive {
            if let playlist = model.playlist {
                EntityHero(
                    title: playlist.name,
                    artwork: { MediaArtwork(path: model.playlistArtwork, tier: .hero, seed: playlist.name) },
                    actions: { playbackButtons(projection) }
                )
                .libraryListRow()
            } else if model.activeID != nil && projection.playbackList.contains(where: \.isPlayable) {
                ActionBar { playbackButtons(projection) }
                    .libraryListRow()
            }
        }
        if let label = activeFilterLabel {
            HStack {
                Chip(label, isSelected: true, showCheckmark: false) { clearFilter() }
                Spacer(minLength: 0)
            }
            .libraryListRow()
        }
    }

    private var activeFilterLabel: String? {
        if model.isAlbums { return model.activeAlbumFilter.label }
        return model.isSongs && model.showsDownloadedSongsOnly ? StationMessages.main("library.filterDownloaded") : nil
    }

    private func clearFilter() {
        if model.isAlbums { model.activeAlbumFilter = .none } else { model.showsDownloadedSongsOnly = false }
    }

    private func playbackButtons(_ projection: LibraryProjection) -> some View {
        CollectionPlaybackButtons(
            items: projection.playbackList,
            title: model.resolvedTitle,
            showsShuffle: model.isSongs || model.playlist != nil || model.activeID == CollectionSection.favourites.rawValue,
            showsDj: model.activeID != CollectionSection.stationPodcasts.rawValue,
            djButtonTitle: StationMessages.native("nav.dj"),
            playOverride: model.isRadio ? { tracks, idx, _ in
                try await model.startRadio(from: tracks[idx])
            } : nil,
            onError: { interactions.actionFailure = $0 }
        )
    }

    private var emptyView: some View {
        let content = model.emptyContent(locale: locale)
        return LibraryEmptyView(icon: content.icon, title: content.title, message: content.message)
    }

    // MARK: - Rows

    @ViewBuilder
    private func rowView(for item: PlayableItem, at playbackIdx: Int, list: [PlayableItem]) -> some View {
        if item.isBrowsable {
            NavigationLink(value: model.destination(for: item)) {
                ArtworkMediaRow(
                    title: model.browsableTitle(item),
                    subtitle: item.subtitle,
                    artwork: item.artworkURL,
                    duration: item.durationSec
                )
            }
            .buttonStyle(.plain)
            .contextMenu {
                if model.activeID == CollectionSection.bookmarks.rawValue {
                    CollectionActionButtons(ref: item.id, title: item.title, actions: [], controls: interactions.collectionControls)
                } else if model.activeID == CollectionSection.playlists.rawValue, let playlist = model.playlist(ref: item.id) {
                    LibraryPlaylistMenu(model: model, playlist: playlist, controls: interactions.collectionControls)
                }
            }
        } else {
            let isSelecting = model.selection.isActive
            SongRowView(
                item: item,
                isPlaying: model.isPlaying(item),
                isDownloaded: model.isDownloaded(item),
                isSelecting: isSelecting,
                isSelected: isSelecting && model.selection.isSelected(item),
                onTap: {
                    haptics.selection()
                    if isSelecting {
                        model.selection.toggle(item)
                    } else {
                        play(list, startingAt: playbackIdx)
                    }
                }
            ) {
                LibrarySongMenu(
                    model: model,
                    item: item,
                    interactions: interactions,
                    onSelect: model.supportsMultiSelect ? {
                        haptics.selection()
                        model.selection.enter(selecting: item)
                    } : nil
                )
            }
            .disabled(!model.canPlay(item))
        }
    }

    private func play(_ items: [PlayableItem], startingAt idx: Int) {
        Task {
            do {
                try await model.play(items, startingAt: idx)
            } catch {
                interactions.actionFailure = error.localizedDescription
            }
        }
    }
}
