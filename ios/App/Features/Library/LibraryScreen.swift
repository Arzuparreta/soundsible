import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct LibraryScreen: View {
    @State private var model: LibraryModel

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
    private let design = DesignAppearance()

    init(model: LibraryModel) {
        _model = State(initialValue: model)
    }

    var body: some View {
        let rows = model.rows(locale: locale)
        let playbackList = rows.map(\.item)

        VStack(spacing: 0) {
            if model.isTabRoot {
                segmentStrip
                    .padding(.vertical, 8)
                    .background(.bar)
            }

            List {
                if model.requiresStationUpdate || model.collectionFailure != nil {
                    Section {
                        StationUpdateBanner()
                        if let msg = model.collectionFailure {
                            FormNoticeBanner(tone: .warning, message: msg)
                        }
                    }
                }

                if let playlist = model.playlist, let artwork = model.playlistArtwork {
                    Section {
                        HStack {
                            Spacer()
                            MediaArtwork(path: artwork, tier: .hero, seed: playlist.name)
                                .frame(width: 148, height: 148)
                                .clipShape(.rect(cornerRadius: DesignTokens.radiusMd))
                                .overlay {
                                    RoundedRectangle(cornerRadius: DesignTokens.radiusMd)
                                        .stroke(design.palette.hairlineSoft.swiftUIColor, lineWidth: 1)
                                }
                            Spacer()
                        }
                        .listRowBackground(Color.clear)
                    }
                }

                if model.activeID != nil && playbackList.contains(where: \.isPlayable) {
                    Section {
                        CollectionPlaybackActionBar(
                            items: playbackList,
                            title: model.resolvedTitle,
                            showsShuffle: model.isSongs || model.playlist != nil || model.activeID == CollectionSection.favourites.rawValue,
                            showsDj: model.activeID != CollectionSection.stationPodcasts.rawValue,
                            djButtonTitle: StationMessages.native("nav.dj"),
                            playOverride: model.isRadio ? { tracks, idx, _ in
                                try await model.startRadio(from: tracks[idx])
                            } : nil,
                            onError: { interactions.actionFailure = $0 }
                        )
                        .listRowInsets(EdgeInsets(top: 6, leading: design.density.gutter, bottom: 6, trailing: design.density.gutter))
                    }
                }

                if model.isAlbums, let label = model.activeAlbumFilter.label {
                    Button {
                        model.activeAlbumFilter = .none
                    } label: {
                        Label(label, systemImage: "xmark.circle")
                    }
                }

                if rows.isEmpty {
                    Section {
                        emptyView
                    }
                } else {
                    Section {
                        ForEach(rows) { row in
                            rowView(for: row.item, at: row.playbackIndex, list: playbackList)
                        }
                    }
                }
            }
            .listStyle(.plain)
        }
        .navigationTitle(model.resolvedTitle)
        .navigationBarTitleDisplayMode(model.isTabRoot ? .large : .inline)
        .toolbar { toolbarContent }
        .pageInteractions(interactions)
        .sheet(item: $editingPlaylist) { target in
            PlaylistTracksEditorSheet(playlist: target.playlist, controls: interactions.collectionControls)
        }
        .sheet(isPresented: $reorderingPlaylists) {
            PlaylistOrderEditorSheet(controls: interactions.collectionControls)
        }
        .refreshable {
            await model.refresh()
        }
        .searchable(
            text: $model.filterText,
            prompt: Text(model.filter != nil ? StationMessages.main("library.filterCollection") : StationMessages.native("nav.search"))
        )
    }

    private var segmentStrip: some View {
        ScrollableChipBar {
            ForEach(LibraryTopSegment.allCases) { segment in
                Chip(segment.title, isSelected: model.selectedSegment == segment, showCheckmark: false) {
                    model.selectedSegment = segment
                }
            }
        }
    }

    @ViewBuilder
    private var emptyView: some View {
        let activeID = model.activeID
        if activeID == "bookmarks" {
            ContentUnavailableView(
                StationMessages.main("savedEntities.title"),
                systemImage: "bookmark",
                description: Text(StationMessages.main("savedEntities.empty"))
            )
        } else if activeID == "playlists" {
            ContentUnavailableView(StationMessages.main("playlists.empty"), systemImage: "music.note.list")
        } else if activeID?.hasPrefix("playlist:") == true {
            ContentUnavailableView(StationMessages.main("playlistDetail.empty"), systemImage: "music.note.list")
        } else if activeID == "offline" {
            ContentUnavailableView(StationMessages.main("library.filterDownloaded"), systemImage: "arrow.down.circle")
        } else if !model.filterText.isEmpty || (model.isAlbums && model.activeAlbumFilter != .none) {
            ContentUnavailableView(StationMessages.main("library.noCollectionMatches"), systemImage: "magnifyingglass")
        } else {
            ContentUnavailableView(StationMessages.shell("nav.library"), systemImage: "music.note.list")
        }
    }

    @ViewBuilder
    private func rowView(for item: PlayableItem, at playbackIdx: Int, list: [PlayableItem]) -> some View {
        if item.isBrowsable {
            NavigationLink(value: model.destination(for: item)) {
                ArtworkMediaRow(
                    title: model.browsableTitle(item),
                    subtitle: item.subtitle,
                    artwork: item.artworkURL,
                    isRound: model.activeID == "artists",
                    duration: item.durationSec
                )
            }
            .contextMenu {
                if model.activeID == "bookmarks" {
                    CollectionActionButtons(ref: item.id, title: item.title, actions: [], controls: interactions.collectionControls)
                } else if model.activeID == "playlists", let list = model.playlist(ref: item.id) {
                    playlistMenu(list)
                }
            }
        } else {
            SongRowView(
                item: item,
                isPlaying: model.isPlaying(item),
                isDownloaded: model.isDownloaded(item),
                onTap: {
                    haptics.selection()
                    play(list, startingAt: playbackIdx)
                }
            ) {
                songMenu(for: item)
            }
            .disabled(!model.canPlay(item))
        }
    }

    @ViewBuilder
    private func songMenu(for item: PlayableItem) -> some View {
        if item.isPlayable && !model.isRadio {
            PlaybackRequestActions(item: item, actions: [.playNext, .addToQueue])
            PlayOnDeviceAction(item: item, selection: $interactions.remotePlaybackSelection)
            DjTrackActions(item: item, onError: { interactions.actionFailure = $0 })
            if let artistRef = model.artistRef(for: item) {
                NavigationLink(value: Route.page(artistRef, title: item.artist)) {
                    Label(StationMessages.native("actions.goToArtist"), systemImage: "person.wave.2")
                }
            }
            if let albumRef = model.albumRef(for: item) {
                NavigationLink(value: Route.page(albumRef, title: item.album)) {
                    Label(StationMessages.native("actions.openAlbum"), systemImage: "square.stack")
                }
            }
        }
        if !model.isRadio {
            TrackShareAction(item: item)
        }
        if !model.isRadio, let ref = model.itemRef(for: item) {
            CollectionActionButtons(
                ref: ref,
                title: item.title,
                actions: [],
                controls: interactions.collectionControls,
                keys: item.collectionKeys ?? [],
                metadataRef: item.stationFileRef,
                trackID: item.trackID
            )
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if model.activeID != "overview" {
            ToolbarItemGroup(placement: .topBarTrailing) {
                trailingToolbarItems
            }
        }
    }

    @ViewBuilder
    private var trailingToolbarItems: some View {
        if model.isSongs {
            songsMenu
        } else if model.isAlbums {
            albumsMenu
        } else if model.activeID == "playlists" {
            playlistsToolbarItems
        } else if let playlist = model.playlist {
            playlistDetailToolbarMenu(playlist)
        } else if model.activeID != nil {
            Menu { offlineActions } label: {
                Label(StationMessages.shell("common.more"), systemImage: "ellipsis.circle")
            }
        }
    }

    @ViewBuilder
    private var playlistsToolbarItems: some View {
        if model.canReorderPlaylists {
            Button {
                reorderingPlaylists = true
            } label: {
                Label(StationMessages.main("musicExplorer.edit"), systemImage: "arrow.up.arrow.down")
            }
        }
        if model.canEditPlaylists {
            Button {
                interactions.collectionControls.sheet = .createPlaylist
            } label: {
                Label(StationMessages.main("playlists.new"), systemImage: "plus")
            }
        }
    }

    private func playlistDetailToolbarMenu(_ playlist: SyncPlaylist) -> some View {
        Menu {
            if model.canEditPlaylists {
                Button {
                    editingPlaylist = PlaylistEditTarget(playlist: playlist)
                } label: {
                    Label(StationMessages.main("musicExplorer.edit"), systemImage: "pencil")
                }
            }
            playlistMenu(playlist, dismissOnDelete: true)
            offlineActions
        } label: {
            Label(StationMessages.main("playlistDetail.ariaOptions"), systemImage: "ellipsis.circle")
        }
    }

    private var songsMenu: some View {
        Menu {
            Picker(StationMessages.main("library.sortTitle"), selection: $model.songsSort) {
                Text(StationMessages.main("library.sortRecent")).tag(LibrarySongsPolicy.Sort.recent)
                Text(StationMessages.main("library.sortAZ")).tag(LibrarySongsPolicy.Sort.az)
                Text(StationMessages.main("library.sortFavFirst")).tag(LibrarySongsPolicy.Sort.fav)
            }
            Section(StationMessages.main("library.filterTitle")) {
                Toggle(
                    StationMessages.main("library.filterDownloaded"),
                    isOn: $model.showsDownloadedSongsOnly
                )
            }
            Section { offlineActions }
        } label: {
            Label(StationMessages.main("library.sortTitle"), systemImage: "line.3.horizontal.decrease.circle")
        }
    }

    private var albumsMenu: some View {
        let genres = model.albumGenres
        let years = model.albumYears
        return Menu {
            Picker(StationMessages.main("library.albumSortTitle"), selection: $model.albumsSort) {
                ForEach(model.availableAlbumSorts, id: \.self) { sort in
                    Text(StationMessages.main("library.albumSort.\(sort.rawValue)")).tag(sort)
                }
            }
            if model.hasAlbumBrowseMetadata {
                Section(StationMessages.main("library.albumFilterTitle")) {
                    albumFilterButton(StationMessages.main("library.albumFilterAll"), filter: .none)
                    Menu(StationMessages.main("library.albumFilterByGenre")) {
                        ForEach(genres, id: \.self) { g in albumFilterButton(g, filter: .genre(g)) }
                    }
                    .disabled(genres.isEmpty)
                    Menu(StationMessages.main("library.albumFilterByYear")) {
                        ForEach(years, id: \.self) { y in albumFilterButton(String(y), filter: .year(y)) }
                    }
                    .disabled(years.isEmpty)
                }
            }
        } label: {
            Label(StationMessages.main("library.albumSortTitle"), systemImage: "line.3.horizontal.decrease.circle")
        }
    }

    private func albumFilterButton(_ label: String, filter: AlbumBrowsePolicy.Filter) -> some View {
        Button {
            model.activeAlbumFilter = filter
        } label: {
            if model.activeAlbumFilter == filter {
                Label(label, systemImage: "checkmark")
            } else {
                Text(label)
            }
        }
    }

    @ViewBuilder
    private var offlineActions: some View {
        if model.isDownloadingActive {
            Text(StationMessages.main("downloads.phaseDownloading"))
        } else if model.canSaveOffline(locale: locale) {
            Button {
                model.saveOffline(locale: locale)
            } label: {
                Label(StationMessages.native("offline.saveCollection"), systemImage: "arrow.down.circle")
            }
            if model.hasOfflineCopies(locale: locale) {
                Button(role: .destructive) {
                    model.removeOffline()
                } label: {
                    Label(StationMessages.native("offline.removeCollection"), systemImage: "trash")
                }
            }
        }
    }

    @ViewBuilder
    private func playlistMenu(_ playlist: SyncPlaylist, dismissOnDelete: Bool = false) -> some View {
        DuplicatePlaylistButton(ref: playlist.ref, controls: interactions.collectionControls)
        if let ids = model.editablePlaylistItemIDs(playlist) {
            if model.canChangePlaylistArtwork {
                Button {
                    interactions.collectionControls.sheet = .playlistArtwork(playlist.ref)
                } label: {
                    Label(StationMessages.main("playlistActions.changeCover"), systemImage: "photo")
                }
            }
            Button {
                interactions.collectionControls.sheet = .renamePlaylist(playlist, expectedIDs: ids)
            } label: {
                Label(StationMessages.main("playlistActions.renameTitle"), systemImage: "pencil")
            }
            Button(role: .destructive) {
                interactions.collectionControls.confirmation = CollectionControls.Confirmation(
                    title: StationMessages.main("playlistActions.deleteList"),
                    message: StationMessages.main("playlistActions.deleteMsg", params: ["name": playlist.name]),
                    button: StationMessages.main("playlistActions.deleteConfirm")
                ) {
                    Task {
                        await interactions.collectionControls.perform(
                            .deletePlaylist,
                            CommandRequest(ref: playlist.ref, expectedTrackIds: ids),
                            on: model.collectionStore,
                            completion: { if dismissOnDelete { dismiss() } }
                        )
                    }
                }
            } label: {
                Label(StationMessages.main("playlistActions.deleteList"), systemImage: "trash")
            }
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
