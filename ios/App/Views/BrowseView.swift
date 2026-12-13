import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

/// One collection screen, projected locally from the account's Sync document.
struct BrowseView: View {
    let itemID: String?
    let title: String

    @Environment(AppModel.self) private var model
    @Environment(PlayerModel.self) private var player
    @Environment(OfflineStore.self) private var offline
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss

    @AppStorage("library:sort") private var songsSort = LibrarySongsPolicy.Sort.recent
    @AppStorage("library:filter") private var songsFilter = "all"
    @AppStorage("library:albumSort") private var albumsSort = AlbumBrowsePolicy.defaultSort
    @AppStorage("library:albumFilter") private var albumsFilter = ""
    @State private var remotePlaybackSelection: PlayOnDeviceSelection?
    @State private var cachedSongFavourites: [CarItem] = []
    @State private var filterText = ""
    @State private var cachedItems: [CarItem] = []
    @State private var collectionControls = CollectionControls()
    @State private var draft: PlaylistDraft?
    @State private var playlistOrderDraft: PlaylistOrderDraft?
    @State private var isLoading = true
    @State private var failure: String?
    /// Where the last session stopped; only `recently-played` carries it.
    @State private var resumeState: RemotePlaybackState?

    private var collectionView: CarItemsResponse? {
        guard itemID != "recently-played" else { return nil }
        return model.collection?.items(for: itemID)
    }

    private var items: [CarItem] { collectionView?.items ?? cachedItems }
    private var browseFailure: String? { failure ?? model.stationFailure ?? model.collectionFailure }
    private var displayedTitle: String { collectionView?.title ?? title }
    private var playlist: SyncPlaylist? { itemID.flatMap { model.collection?.playlist(ref: $0) } }

    private var libraryDetail: Bool {
        itemID?.hasPrefix("album:") == true || itemID?.hasPrefix("artist:") == true
    }

    private var isEditing: Bool { draft != nil || playlistOrderDraft != nil }

    private var filter: BrowseCollectionFilter? { BrowseCollectionFilter(destination: itemID) }

    private var isSongs: Bool { itemID == "all-tracks" }
    private var isAlbums: Bool { itemID == "albums" }
    private var hasAlbumBrowseMetadata: Bool { model.collection?.hasAlbumBrowseMetadata == true }

    private var activeAlbumFilter: AlbumBrowsePolicy.Filter {
        hasAlbumBrowseMetadata ? AlbumBrowsePolicy.Filter(stored: albumsFilter) : .none
    }

    private var albumSortSelection: Binding<AlbumBrowsePolicy.Sort> {
        Binding {
            hasAlbumBrowseMetadata ? albumsSort : SyncCollection.legacyAlbumSort(albumsSort)
        } set: { albumsSort = $0 }
    }

    private var songsDownloadedOnly: Binding<Bool> {
        Binding {
            songsFilter == LibrarySongsPolicy.downloadedFilter
        } set: { enabled in
            songsFilter = enabled ? LibrarySongsPolicy.downloadedFilter : "all"
        }
    }

    private var displayedItems: [CarItem] {
        if isAlbums {
            return model.collection?.libraryAlbums(sort: albumsSort, filter: activeAlbumFilter, locale: locale)
                ?? SyncCollection.cachedLibraryAlbums(cachedItems, sort: albumsSort, locale: locale)
        }
        guard isSongs else { return items }
        return model.collection?.librarySongs(sort: songsSort, filter: songsFilter, locale: locale)
            ?? SyncCollection.cachedLibrarySongs(
                cachedItems, favourites: cachedSongFavourites, sort: songsSort, filter: songsFilter, locale: locale
            )
    }

    var body: some View {
        let source = displayedItems
        let rows = BrowseCollectionFilter.rows(source, filter: filter, text: filterText)
        let playbackItems = rows.map(\.item)
        collectionList(rows: rows, playbackItems: playbackItems)
        .navigationTitle(displayedTitle)
        .navigationBarTitleDisplayMode(itemID == nil ? .large : .inline)
        .environment(\.editMode, .constant(isEditing ? .active : .inactive))
        .toolbar { collectionToolbar }
        .collectionPresentation(collectionControls)
        .playOnDevicePicker($remotePlaybackSelection)
        .overlay {
            if model.stationSession?.requiresUpdate == true || isEditing {
                EmptyView()
            } else if isLoading, items.isEmpty, browseFailure == nil {
                ProgressView()
            } else if !isLoading, items.isEmpty, browseFailure == nil {
                emptyState
            }
        }
        .refreshable {
            await model.refreshSession()
            await load()
        }
        .task(id: model.stationSession) { await load() }
        .onChange(of: model.collection?.playlists, initial: true) { _, _ in
            if let collection = model.collection, model.useLegacyBrowseCache {
                offline.migratePins(collection.playlistPinAliases)
            }
        }
    }

    @ViewBuilder
    private func collectionList(rows: [BrowseCollectionFilter.Row], playbackItems: [CarItem]) -> some View {
        if let filter, !isEditing, model.stationSession?.requiresUpdate != true {
            list(rows: rows, playbackItems: playbackItems)
                .searchable(
                    text: $filterText, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: Text(collectionText(filter == .episodes ? "library.filterLoadedEpisodes" : "library.filterCollection"))
                )
        } else {
            list(rows: rows, playbackItems: playbackItems)
        }
    }

    private func list(rows: [BrowseCollectionFilter.Row], playbackItems: [CarItem]) -> some View {
        List {
            collectionStatus
            if let playlistOrderDraft {
                ForEach(playlistOrderDraft.playlists, id: \.ref) { playlist in
                    Label(playlist.name, systemImage: "music.note.list")
                        .moveDisabled(collectionControls.busy)
                }
                .onMove { offsets, index in
                    guard !collectionControls.busy else { return }
                    self.playlistOrderDraft?.playlists.move(fromOffsets: offsets, toOffset: index)
                }
            } else if let draft {
                ForEach(draft.entries) { entry in
                    Group {
                        if let item = entry.item {
                            trackLabel(item)
                        } else {
                            Label("Unavailable track", systemImage: "music.note")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .deleteDisabled(entry.item == nil)
                }
                .onMove { draftMove(from: $0, to: $1) }
                .onDelete { draftDelete(at: $0) }
            } else {
                if let playlist, let artwork = model.collection?.playlistArtwork(playlist) {
                    MediaArtwork(path: artwork)
                        .frame(width: 128, height: 128)
                        .clipShape(.rect(cornerRadius: DesignTokens.radiusSm))
                        .frame(maxWidth: .infinity)
                        .listRowSeparator(.hidden)
                }
                if (libraryDetail || isSongs), let first = playbackItems.firstIndex(where: \.isPlayable) {
                    Button {
                        play(playbackItems, startingAt: first)
                    } label: {
                        Label(StationMessages.shell("common.play"), systemImage: "play.fill")
                    }
                    if isSongs {
                        Button {
                            let candidates = playbackItems.indices.filter { playbackItems[$0].isPlayable }
                            play(playbackItems, startingAt: candidates.randomElement() ?? first, shuffled: true)
                        } label: {
                            Label(StationMessages.shell("nowPlaying.shuffle"), systemImage: "shuffle")
                        }
                    }
                }
                if rows.isEmpty, !items.isEmpty, model.stationSession?.requiresUpdate != true {
                    ContentUnavailableView(
                        collectionText(isAlbums && activeAlbumFilter != .none && filterText.isEmpty
                            ? "library.emptyAlbumFilter" : "library.noCollectionMatches"),
                        systemImage: "magnifyingglass"
                    )
                }
                if isAlbums, let label = activeAlbumFilter.label {
                    Button {
                        albumsFilter = AlbumBrowsePolicy.Filter.none.stored
                    } label: {
                        Label(label, systemImage: "xmark.circle")
                    }
                    .accessibilityLabel(collectionText("library.albumFilterAll"))
                    .accessibilityValue(label)
                }
                ForEach(rows) { row in
                    self.row(for: row.item, at: row.playbackIndex, playbackItems: playbackItems)
                }
            }
        }
        .listStyle(.plain)
    }

    @ViewBuilder
    private var collectionStatus: some View {
        if model.stationSession?.requiresUpdate == true {
            Label {
                switch model.stationSession {
                case .updateApp:
                    Text("Update the Soundsible app to connect to this station.")
                default:
                    Text("Update Soundsible on the server to connect from this app.")
                }
            } icon: {
                Image(systemName: "arrow.trianglehead.clockwise")
            }
        } else if let failure = browseFailure, items.isEmpty {
            ContentUnavailableView(
                "Could not reach your Soundsible",
                systemImage: "wifi.exclamationmark",
                description: Text(failure)
            )
        } else if let failure = browseFailure {
            // The saved copy is on screen; say it is one, and why.
            Label {
                Text("Showing the last saved copy. \(failure)")
            } icon: {
                Image(systemName: "wifi.exclamationmark")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
    }

    @ToolbarContentBuilder
    private var collectionToolbar: some ToolbarContent {
        if let playlistOrderDraft {
            ToolbarItem(placement: .cancellationAction) {
                Button(StationMessages.shell("common.cancel")) { self.playlistOrderDraft = nil }
                    .disabled(collectionControls.busy)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(StationMessages.shell("common.save")) { save(playlistOrderDraft) }
                    .disabled(collectionControls.busy || !model.canReorderPlaylists)
            }
        } else if let draft {
            ToolbarItem(placement: .cancellationAction) {
                Button(StationMessages.shell("common.cancel")) { self.draft = nil }
                    .disabled(collectionControls.busy)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(StationMessages.shell("common.save")) { save(draft) }
                    .disabled(collectionControls.busy || !model.canEditPlaylists)
            }
        } else {
            ToolbarItem(placement: .topBarTrailing) {
                collectionToolbarControl
            }
            if itemID == "playlists", model.canReorderPlaylists,
               let playlists = model.collection?.playlists, playlists.count > 1 {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        playlistOrderDraft = PlaylistOrderDraft(playlists: playlists)
                    } label: {
                        Label(collectionText("musicExplorer.edit"), systemImage: "arrow.up.arrow.down")
                    }
                    .disabled(collectionControls.busy)
                }
            }
        }
    }

    @ViewBuilder
    private var collectionToolbarControl: some View {
        if itemID == nil {
            NavigationLink {
                SettingsView()
            } label: {
                Image(systemName: "gearshape")
            }
        } else if isSongs {
            songsBrowseMenu
        } else if isAlbums {
            albumsBrowseMenu
        } else if itemID == "podcasts" {
            NavigationLink {
                BrowseView(itemID: "station-podcasts", title: String(localized: "Station downloads"))
            } label: {
                Label("Station downloads", systemImage: "arrow.down.circle")
            }
        } else if itemID == "playlists", model.canEditPlaylists {
            Button {
                collectionControls.sheet = .createPlaylist
            } label: {
                Label(collectionText("playlists.new"), systemImage: "plus")
            }
            .disabled(collectionControls.busy)
        } else if let playlist, model.canEditPlaylists || model.canDuplicatePlaylists {
            Menu {
                if model.canEditPlaylists, let snapshot = playlistDraft(for: playlist), !snapshot.entries.isEmpty {
                    Button("Edit tracks", systemImage: "pencil") { draft = snapshot }
                }
                playlistActions(playlist, dismissOnDelete: true)
                offlineActions
            } label: {
                Label(collectionText("playlistDetail.ariaOptions"), systemImage: "ellipsis.circle")
            }
            .disabled(collectionControls.busy)
        } else if offline.isDownloading(itemID) {
            ProgressView().accessibilityLabel("Downloading")
        } else if !playableItems.isEmpty {
            Menu {
                offlineActions
            } label: {
                Label(StationMessages.shell("common.more"), systemImage: "ellipsis.circle")
            }
        }
    }

    private var songsBrowseMenu: some View {
        Menu {
            Picker(collectionText("library.sortTitle"), selection: $songsSort) {
                Text(collectionText("library.sortRecent")).tag(LibrarySongsPolicy.Sort.recent)
                Text(collectionText("library.sortAZ")).tag(LibrarySongsPolicy.Sort.az)
                Text(collectionText("library.sortFavFirst")).tag(LibrarySongsPolicy.Sort.fav)
            }
            Section(collectionText("library.filterTitle")) {
                Toggle(collectionText("library.filterDownloaded"), isOn: songsDownloadedOnly)
            }
            Section {
                offlineActions
            }
        } label: {
            Label(collectionText("library.sortTitle"), systemImage: "line.3.horizontal.decrease.circle")
                .symbolVariant(songsDownloadedOnly.wrappedValue ? .fill : .none)
        }
    }

    private var albumsBrowseMenu: some View {
        let genres = model.collection?.albumGenres ?? []
        let years = model.collection?.albumYears ?? []
        return Menu {
            Picker(collectionText("library.albumSortTitle"), selection: albumSortSelection) {
                ForEach(hasAlbumBrowseMetadata ? AlbumBrowsePolicy.Sort.allCases : AlbumBrowsePolicy.legacySorts,
                        id: \.self) { sort in
                    Text(collectionText("library.albumSort.\(sort.rawValue)")).tag(sort)
                }
            }
            if hasAlbumBrowseMetadata {
                Section(collectionText("library.albumFilterTitle")) {
                    albumFilterButton(collectionText("library.albumFilterAll"), filter: .none)
                    Menu(collectionText("library.albumFilterByGenre")) {
                        ForEach(genres, id: \.self) { genre in
                            albumFilterButton(genre, filter: .genre(genre))
                        }
                    }
                    .disabled(genres.isEmpty)
                    Menu(collectionText("library.albumFilterByYear")) {
                        ForEach(years, id: \.self) { year in
                            albumFilterButton(String(year), filter: .year(year))
                        }
                    }
                    .disabled(years.isEmpty)
                }
            }
        } label: {
            Label(collectionText("library.albumSortTitle"), systemImage: "line.3.horizontal.decrease.circle")
                .symbolVariant(activeAlbumFilter == .none ? .none : .fill)
        }
    }

    private func albumFilterButton(_ title: String, filter: AlbumBrowsePolicy.Filter) -> some View {
        Button {
            albumsFilter = filter.stored
        } label: {
            if activeAlbumFilter == filter {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
        .accessibilityAddTraits(activeAlbumFilter == filter ? .isSelected : [])
    }

    @ViewBuilder
    private var offlineActions: some View {
        if offline.isDownloading(itemID) {
            Text("Downloading")
        } else if !playableItems.isEmpty {
            Button(action: pinForOffline) {
                Label("Make available offline", systemImage: "arrow.down.circle")
            }
            Button(role: .destructive, action: removeDownloads) {
                Label("Remove downloads", systemImage: "trash")
            }
        }
    }

    private struct PlaylistOrderDraft {
        let expectedOrder: [SyncPlaylist]
        var playlists: [SyncPlaylist]

        init(playlists: [SyncPlaylist]) {
            expectedOrder = playlists
            self.playlists = playlists
        }
    }

    private func save(_ draft: PlaylistOrderDraft) {
        guard draft.playlists.map(\.ref) != draft.expectedOrder.map(\.ref) else {
            playlistOrderDraft = nil
            return
        }
        Task {
            await collectionControls.perform(
                .reorderPlaylists,
                CommandRequest(
                    ref: "station:collection", expectedOrder: draft.expectedOrder.map(\.name),
                    order: draft.playlists.map(\.name)
                ),
                on: model,
                onFailure: { error in
                    // The model has refreshed Sync. Start the next edit from its new order.
                    if case SoundsibleError.http(status: 409, message: _) = error {
                        playlistOrderDraft = nil
                    }
                },
                completion: { playlistOrderDraft = nil }
            )
        }
    }

    private struct PlaylistDraft {
        nonisolated struct Entry: Identifiable {
            let id: Int
            let item: CarItem?
            let itemID: String
        }

        let ref: Ref
        let expectedIDs: [String]
        var entries: [Entry]
    }

    private func playlistIDs(_ playlist: SyncPlaylist) -> [String]? {
        model.collection?.playlistItemIDs(playlist)
    }

    private func playlistDraft(for playlist: SyncPlaylist) -> PlaylistDraft? {
        guard let ids = playlistIDs(playlist) else { return nil }
        let rowsByID = Dictionary(items.compactMap { row in row.itemID.map { ($0, row) } },
                                  uniquingKeysWith: { first, _ in first })
        let entries = ids.enumerated().map { index, id in
            PlaylistDraft.Entry(id: index, item: rowsByID[id], itemID: id)
        }
        return PlaylistDraft(ref: playlist.ref, expectedIDs: ids, entries: entries)
    }

    private func draftMove(from offsets: IndexSet, to index: Int) {
        guard !collectionControls.busy else { return }
        draft?.entries.move(fromOffsets: offsets, toOffset: index)
    }

    private func draftDelete(at offsets: IndexSet) {
        guard !collectionControls.busy, let draft else { return }
        let removable = IndexSet(offsets.filter { draft.entries[$0].item != nil })
        self.draft?.entries.remove(atOffsets: removable)
    }

    private func save(_ draft: PlaylistDraft) {
        let ids = draft.entries.map(\.itemID)
        guard ids != draft.expectedIDs else {
            self.draft = nil
            return
        }
        Task {
            await collectionControls.perform(
                .updatePlaylist, CommandRequest(ref: draft.ref, expectedTrackIds: draft.expectedIDs, trackIds: ids),
                on: model, completion: { self.draft = nil }
            )
        }
    }

    @ViewBuilder
    private func playlistActions(_ playlist: SyncPlaylist, dismissOnDelete: Bool = false) -> some View {
        DuplicatePlaylistButton(ref: playlist.ref, controls: collectionControls)
        if model.canEditPlaylists, let ids = playlistIDs(playlist) {
            if model.capabilities.contains(.playlistArtwork) {
                Button {
                    collectionControls.sheet = .playlistArtwork(playlist.ref)
                } label: {
                    Label(collectionText("playlistActions.changeCover"), systemImage: "photo")
                }
                .disabled(collectionControls.busy)
            }
            Button {
                collectionControls.sheet = .renamePlaylist(playlist, expectedIDs: ids)
            } label: {
                Label(collectionText("playlistActions.renameTitle"), systemImage: "pencil")
            }
            .disabled(collectionControls.busy)
            Button(role: .destructive) {
                collectionControls.confirmation = CollectionControls.Confirmation(
                    title: collectionText("playlistActions.deleteList"),
                    message: collectionText("playlistActions.deleteMsg", ["name": playlist.name]),
                    button: collectionText("playlistActions.deleteConfirm")
                ) {
                    Task {
                        await collectionControls.perform(
                            .deletePlaylist, CommandRequest(ref: playlist.ref, expectedTrackIds: ids), on: model,
                            completion: { if dismissOnDelete { dismiss() } }
                        )
                    }
                }
            } label: {
                Label(collectionText("playlistActions.deleteList"), systemImage: "trash")
            }
            .disabled(collectionControls.busy)
        } else if model.canEditPlaylists {
            Text("Playlist editing requires the full track list.")
        }
    }

    private func removeDownloads() {
        guard let itemID else { return }
        offline.unpin(collectionID: itemID)
        if model.useLegacyBrowseCache, itemID.hasPrefix("playlist:") {
            offline.unpin(collectionID: SyncCollection.legacyPlaylistID(name: title))
        }
    }

    /// A node with nothing in it says so, instead of a blank screen that reads
    /// as still loading or broken.
    @ViewBuilder
    private var emptyState: some View {
        if itemID?.hasPrefix("podcast:") == true {
            ContentUnavailableView(
                "No downloaded episodes",
                systemImage: "mic",
                description: Text("Episodes you download in Soundsible appear here.")
            )
        } else if itemID == "bookmarks" {
            ContentUnavailableView(
                collectionText("savedEntities.title"), systemImage: "bookmark",
                description: Text(collectionText("savedEntities.empty"))
            )
        } else if itemID == "playlists" {
            ContentUnavailableView(
                collectionText("playlists.empty"), systemImage: "music.note.list"
            )
        } else if itemID?.hasPrefix("playlist:") == true {
            ContentUnavailableView(collectionText("playlistDetail.empty"), systemImage: "music.note.list")
        } else {
            ContentUnavailableView("Nothing here yet", systemImage: "music.note.list")
        }
    }

    private var playableItems: [CarItem] {
        items.filter(\.isPlayable)
    }

    @ViewBuilder
    private func row(for item: CarItem, at index: Int, playbackItems: [CarItem]) -> some View {
        if item.isBrowsable {
            NavigationLink {
                if item.id.hasPrefix("show:") || itemID == "bookmarks" {
                    ContentPageScreen(destination: .entity(item.id, title: item.title))
                } else {
                    BrowseView(itemID: item.id, title: title(for: item))
                }
            } label: {
                if itemID == "bookmarks" || itemID == "albums" || itemID == "artists" || itemID == "playlists" {
                    trackLabel(item)
                } else {
                    MediaRow(title: itemID == nil ? title(for: item) : item.title,
                             subtitle: item.subtitle, duration: item.durationSec)
                }
            }
            .contextMenu {
                if itemID == "bookmarks" {
                    CollectionActionButtons(ref: item.id, title: item.title, actions: [], controls: collectionControls)
                } else if itemID == "playlists", let list = model.collection?.playlist(ref: item.id) {
                    playlistActions(list)
                }
            }
        } else {
            Button {
                play(playbackItems, startingAt: index)
            } label: {
                trackLabel(item)
            }
            .buttonStyle(.plain)
            .disabled(!item.isPlayable || (itemID == "radio" && !model.capabilities.contains(.radio)))
            .contextMenu {
                if item.isPlayable, itemID != "radio" {
                    PlaybackRequestActions(item: item, actions: [.playNext, .addToQueue])
                    PlayOnDeviceAction(item: item, selection: $remotePlaybackSelection)
                }
                if itemID != "radio" {
                    TrackShareAction(item: item)
                }
                if itemID != "radio", let ref = model.collection?.itemRef(for: item) {
                    CollectionActionButtons(
                        ref: ref, title: item.title, actions: [], controls: collectionControls, keys: item.collectionKeys ?? [],
                        metadataRef: item.stationFileRef, trackID: item.trackID
                    )
                }
            }
        }
    }

    private func play(_ items: [CarItem], startingAt index: Int, shuffled: Bool = false) {
        Task {
            do {
                let item = items[index]
                if itemID == "radio" {
                    try await player.startRadio(from: item)
                } else {
                    try await player.playCollection(
                        items, startingAt: index, title: displayedTitle, from: resumePosition(for: item), shuffled: shuffled
                    )
                }
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    private func trackLabel(_ item: CarItem) -> some View {
        ArtworkMediaRow(
            title: item.title, subtitle: item.subtitle, artwork: item.artworkURL,
            duration: item.durationSec, isDownloaded: offline.isAvailableOffline(item)
        )
    }

    private func title(for item: CarItem) -> String {
        if item.id == "all-tracks" { return collectionText("library.songs") }
        if item.id == "bookmarks" { return collectionText("savedEntities.title") }
        if item.id == "albums" { return collectionText("library.albums") }
        if item.id == "artists" { return collectionText("library.artists") }
        if item.id.hasPrefix("podcast:") {
            return String(localized: "\(item.title) · Station downloads")
        }
        return item.title
    }

    private func load() async {
        guard case let .paired(connection) = model.phase else { return }
        let owner = model.cacheOwner(for: connection)
        let recentCache = model.recentBrowseCache(for: owner)
        failure = nil
        isLoading = true
        defer { isLoading = false }
        if isSongs, model.collection == nil {
            cachedSongFavourites = (recentCache.load("favourites")
                ?? (model.useLegacyBrowseCache ? model.browseCache.load("favourites") : nil))?.items ?? []
        }
        if items.isEmpty,
           let saved = recentCache.load(itemID) ?? (model.useLegacyBrowseCache ? model.browseCache.load(itemID) : nil) {
            cachedItems = saved.items
            resumeState = saved.playbackState
        }
        guard itemID == "recently-played", case .compatible = model.stationSession else { return }
        do {
            if model.collection == nil { await model.refreshCollection() }
            guard let collection = model.collection else { return }
            let resume = try await model.client.recentPlayback(using: connection)
            let response = collection.items(for: itemID, resume: resume)
            guard !Task.isCancelled, model.phase == .paired(connection) else { return }
            cachedItems = response.items
            resumeState = response.playbackState
            recentCache.save(response, for: itemID)
        } catch {
            guard !Task.isCancelled else { return }
            failure = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            Log.network.error("Browsing \(itemID ?? "home", privacy: .public) failed: \(failure ?? "", privacy: .public)")
        }
    }

    /// "Resume the latest Soundsible session" means from where it stopped,
    /// not from the top of the track.
    private func resumePosition(for item: CarItem) -> Double? {
        guard let state = resumeState,
              let trackID = state.trackID,
              trackID == item.trackID || trackID == item.id,
              let position = state.positionSec, position.isFinite, position >= 0
        else { return nil }
        return position
    }

    private func pinForOffline() {
        guard let itemID, case let .paired(connection) = model.phase else { return }
        offline.pin(
            collectionID: itemID,
            items: playableItems,
            connection: connection
        )
    }
}
