import Foundation
import SoundsibleContract
import SoundsibleCore

/// The Library tab, or one section of the collection pushed from anywhere:
/// what it lists and in which order, what the listener may change there, and
/// how its rows play.
@MainActor
@Observable
final class LibraryModel {
    /// A pushed section; `nil` is the Library tab with its segment strip.
    let section: CollectionSection?
    let title: String
    var filterText = ""
    var selection = TrackSelection()

    let collectionStore: CollectionStore
    private let session: StationSessionStore
    private let offline: OfflineStore
    private let preferences: PreferencesStore
    private let player: PlaybackController

    /// Bumped when the synced collection or the offline library changes: the
    /// stand-in for the Sync cursor the collection does not expose.
    private var sourceVersion = 0
    @ObservationIgnored private var cachedBase: LibraryProjection.Key?
    @ObservationIgnored private var cachedText: String?
    @ObservationIgnored private var cachedItems: [PlayableItem] = []
    @ObservationIgnored private var cachedPlayable: [PlayableItem] = []
    @ObservationIgnored private var cachedHasOffline = false
    @ObservationIgnored private var cachedProjection: LibraryProjection?

    init(section: CollectionSection?, title: String, app: AppModel) {
        self.section = section
        self.title = title
        self.collectionStore = app.collectionStore
        self.session = app.session
        self.offline = app.offline
        self.preferences = app.preferences
        self.player = app.player
        observeSources()
    }

    private func observeSources() {
        withObservationTracking {
            _ = collectionStore.collection
            _ = offline.library
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.sourceVersion &+= 1
                self?.observeSources()
            }
        }
    }

    // MARK: - Browsing Preferences

    var songsSort: LibrarySongsPolicy.Sort {
        get { preferences.librarySongsSort }
        set { preferences.librarySongsSort = newValue }
    }

    var showsDownloadedSongsOnly: Bool {
        get { preferences.librarySongsFilter == LibrarySongsPolicy.downloadedFilter }
        set { preferences.librarySongsFilter = newValue ? LibrarySongsPolicy.downloadedFilter : "all" }
    }

    /// The album sort as the menu shows it: a legacy sort when the station
    /// sends no album browse metadata.
    var albumsSort: AlbumBrowsePolicy.Sort {
        get { hasAlbumBrowseMetadata ? preferences.libraryAlbumSort : SyncCollection.legacyAlbumSort(preferences.libraryAlbumSort) }
        set { preferences.libraryAlbumSort = newValue }
    }

    var availableAlbumSorts: [AlbumBrowsePolicy.Sort] {
        hasAlbumBrowseMetadata ? AlbumBrowsePolicy.Sort.allCases : AlbumBrowsePolicy.legacySorts
    }

    var activeAlbumFilter: AlbumBrowsePolicy.Filter {
        get { hasAlbumBrowseMetadata ? AlbumBrowsePolicy.Filter(stored: preferences.libraryAlbumFilter) : .none }
        set { preferences.libraryAlbumFilter = newValue.stored }
    }

    // MARK: - What Is Listed

    private var collection: SyncCollection? { collectionStore.collection }

    /// The collection section on screen, `nil` for the overview.
    var activeID: String? { section?.rawValue }

    var isTabRoot: Bool { section == nil }
    var playlist: SyncPlaylist? { activeID.flatMap { collection?.playlist(ref: $0) } }
    var playlistArtwork: MediaPath? { playlist.flatMap { collection?.playlistArtwork($0) } }
    var isSongs: Bool { activeID == CollectionSection.allTracks.rawValue }
    var isAlbums: Bool { activeID == CollectionSection.albums.rawValue }
    var isRadio: Bool { activeID == CollectionSection.radio.rawValue }
    var hasAlbumBrowseMetadata: Bool { collection?.hasAlbumBrowseMetadata == true }
    var albumGenres: [String] { collection?.albumGenres ?? [] }
    var albumYears: [Int] { collection?.albumYears ?? [] }

    var filter: BrowseCollectionFilter? {
        BrowseCollectionFilter(destination: activeID)
    }

    /// The rows on screen with everything derived from them, computed only
    /// when the collection, the sort, the filter or the search text changes.
    func projection(locale: Locale) -> LibraryProjection {
        let base = LibraryProjection.Key(
            version: sourceVersion, section: activeID, localeID: locale.identifier,
            albumSort: preferences.libraryAlbumSort, albumFilter: activeAlbumFilter,
            songsSort: songsSort, songsFilter: preferences.librarySongsFilter
        )
        if cachedBase != base {
            let items = displayedItems(locale: locale)
            let playable = items.filter(\.isPlayable)
            cachedItems = items
            cachedPlayable = playable
            cachedHasOffline = playable.contains(where: offline.isAvailableOffline)
            cachedBase = base
            cachedText = nil
        }
        if cachedText != filterText || cachedProjection == nil {
            let rows = BrowseCollectionFilter.rows(cachedItems, filter: filter, text: filterText)
            cachedProjection = LibraryProjection(
                rows: rows, playbackList: rows.map(\.item),
                playable: cachedPlayable, hasOfflineCopies: cachedHasOffline
            )
            cachedText = filterText
        }
        return cachedProjection ?? LibraryProjection(rows: [], playbackList: [], playable: [], hasOfflineCopies: false)
    }

    private func displayedItems(locale: Locale) -> [PlayableItem] {
        guard let id = activeID else { return collection?.items(for: nil).items ?? [] }
        switch id {
        case CollectionSection.albums.rawValue:
            return collection?.libraryAlbums(sort: preferences.libraryAlbumSort, filter: activeAlbumFilter, locale: locale)
                ?? collection?.items(for: id).items ?? []
        case CollectionSection.allTracks.rawValue:
            return collection?.librarySongs(sort: songsSort, filter: preferences.librarySongsFilter, locale: locale)
                ?? collection?.items(for: id).items ?? []
        case CollectionSection.offline.rawValue:
            let syncedSongs = collection?.items(in: .allTracks).items ?? []
            return syncedSongs.filter { offline.isAvailableOffline($0) }
        default:
            return collection?.items(for: id).items ?? []
        }
    }

    var resolvedTitle: String {
        if selection.isActive && selection.count > 0 {
            return StationMessages.native("selection.selectedCount", params: ["count": "\(selection.count)"])
        }
        guard let section else { return StationMessages.shell("nav.library") }
        if let playlist { return playlist.name }
        return collection?.items(in: section).title ?? title
    }

    var supportsMultiSelect: Bool {
        guard isSongs
            || activeID == CollectionSection.favourites.rawValue
            || activeID == CollectionSection.offline.rawValue else { return false }
        guard collectionStore.canManageCollection else { return false }
        return collectionStore.canEditPlaylists || !(collection?.playlists.isEmpty ?? true)
    }

    func selectedSongRefs(in projection: LibraryProjection) -> [Ref] {
        let pool = cachedPlayable.isEmpty ? projection.playbackList : cachedPlayable
        return selection.selectedRefs(from: pool, resolve: itemRef(for:))
    }

    var pairingGeneration: UUID { session.pairingGeneration }

    var requiresStationUpdate: Bool { session.stationSession?.requiresUpdate == true }
    var collectionFailure: String? { collectionStore.collectionFailure }

    func isPlaying(_ item: PlayableItem) -> Bool { player.isCurrent(item) }
    func isDownloaded(_ item: PlayableItem) -> Bool { offline.isAvailableOffline(item) }

    func canPlay(_ item: PlayableItem) -> Bool {
        item.isPlayable && (!isRadio || session.capabilities.contains(.radio))
    }

    // MARK: - Rows

    /// One entry per destination, in the web's order: the collection first,
    /// then what the station adds. Downloads is the offline songs.
    var hubEntries: [LibraryHubEntry] {
        guard let collection else { return [] }
        let items = collection.items(for: nil).items
        var entries = items.map { item in
            LibraryHubEntry(id: item.id, title: browsableTitle(item), route: destination(for: item))
        }
        entries.append(LibraryHubEntry(
            id: CollectionSection.offline.rawValue,
            title: StationMessages.main("library.downloads"),
            route: .collection(.offline, title: StationMessages.main("library.downloads"))
        ))
        return entries.enumerated()
            .sorted { (LibraryHubEntry.rank($0.element.id), $0.offset) < (LibraryHubEntry.rank($1.element.id), $1.offset) }
            .map(\.element)
    }

    /// The hub shows a skeleton while the first load is in flight.
    var isLoadingCollection: Bool { collection == nil && collectionFailure == nil }

    func destination(for item: PlayableItem) -> Route {
        if item.id.hasPrefix("show:") || activeID == CollectionSection.bookmarks.rawValue {
            return .page(item.id, title: item.title)
        }
        if item.id.hasPrefix("playlist:") {
            return .playlist(item.id, title: item.title)
        }
        return .collection(CollectionSection(rawValue: item.id), title: browsableTitle(item))
    }

    func browsableTitle(_ item: PlayableItem) -> String {
        switch item.id {
        case "favourites": StationMessages.shell("nav.favourites")
        case "podcasts": StationMessages.main("library.podcasts")
        case "all-tracks": StationMessages.main("library.songs")
        case "bookmarks": StationMessages.main("savedEntities.title")
        case "albums": StationMessages.main("library.albums")
        case "artists": StationMessages.main("library.artists")
        case "playlists": StationMessages.main("library.playlists")
        default: item.title
        }
    }

    func playlist(ref: Ref) -> SyncPlaylist? { collection?.playlist(ref: ref) }
    func artistRef(for item: PlayableItem) -> Ref? { collection?.artistRef(for: item) }
    func albumRef(for item: PlayableItem) -> Ref? { collection?.albumRef(for: item) }
    func itemRef(for item: PlayableItem) -> Ref? { collection?.itemRef(for: item) }

    // MARK: - Permissions

    var canEditPlaylists: Bool { collectionStore.canEditPlaylists }

    var canReorderPlaylists: Bool {
        collectionStore.canReorderPlaylists && (collection?.playlists.count ?? 0) > 1
    }

    var canChangePlaylistArtwork: Bool { session.capabilities.contains(.playlistArtwork) }

    /// The track IDs a playlist edit must name, when this account may edit it.
    func editablePlaylistItemIDs(_ playlist: SyncPlaylist) -> [String]? {
        guard canEditPlaylists else { return nil }
        return collection?.playlistItemIDs(playlist)
    }

    // MARK: - Downloads

    var isDownloadingActive: Bool {
        activeID.map { offline.isDownloading($0) } ?? false
    }

    func canSaveOffline(locale: Locale) -> Bool {
        guard let activeID, activeID != CollectionSection.offline.rawValue else { return false }
        return !projection(locale: locale).playable.isEmpty
    }

    func hasOfflineCopies(locale: Locale) -> Bool {
        projection(locale: locale).hasOfflineCopies
    }

    func saveOffline(locale: Locale) {
        guard let activeID, let connection = session.pairedConnection else { return }
        offline.pin(collectionID: activeID, items: projection(locale: locale).playable, connection: connection)
    }

    func cancelOffline() {
        guard let activeID else { return }
        offline.unpin(collectionID: activeID)
    }

    func removeOffline(locale: Locale) {
        guard let activeID else { return }
        offline.removeDownloads(for: projection(locale: locale).playable, collectionID: activeID)
    }

    func playlistItems(for playlist: SyncPlaylist) -> [PlayableItem] {
        collection?.items(for: playlist.ref).items.filter(\.isPlayable) ?? []
    }

    func isDownloading(playlist: SyncPlaylist) -> Bool {
        offline.isDownloading(playlist.ref)
    }

    func hasOfflineCopies(for playlist: SyncPlaylist) -> Bool {
        playlistItems(for: playlist).contains(where: offline.isAvailableOffline)
    }

    func saveOffline(playlist: SyncPlaylist) {
        guard let connection = session.pairedConnection else { return }
        let items = playlistItems(for: playlist)
        guard !items.isEmpty else { return }
        offline.pin(collectionID: playlist.ref, items: items, connection: connection)
    }

    func cancelOffline(playlist: SyncPlaylist) {
        offline.unpin(collectionID: playlist.ref)
    }

    func removeOffline(playlist: SyncPlaylist) {
        offline.removeDownloads(for: playlistItems(for: playlist), collectionID: playlist.ref)
    }

    // MARK: - Playback

    func play(_ items: [PlayableItem], startingAt index: Int) async throws {
        guard items.indices.contains(index) else { return }
        if isRadio {
            try await player.radio.start(from: items[index])
        } else {
            try await player.playCollection(items, startingAt: index, title: resolvedTitle)
        }
    }

    func startRadio(from item: PlayableItem) async throws {
        try await player.radio.start(from: item)
    }

    func refresh() async {
        await collectionStore.refresh()
    }
}
