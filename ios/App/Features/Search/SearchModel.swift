import Foundation
import SoundsibleContract
import SoundsibleCore

/// Search: what the typed query looks up (music, YouTube or one linked
/// video), the station's answer, and the synced songs offered when the
/// station cannot answer.
@MainActor
@Observable
final class SearchModel {
    struct Lookup: Equatable {
        let term: String
        let mode: SearchMode
    }

    var query = "" {
        didSet {
            if submittedYouTubeTerm != searchTerm { submittedYouTubeTerm = nil }
        }
    }
    var category = MusicSearchCategory.all
    private(set) var searchesYouTube = false
    private var submittedYouTubeTerm: String?
    private(set) var page: Page?
    private(set) var loadedLookup: Lookup?
    private(set) var loading = false
    private(set) var failure: String?
    @ObservationIgnored private var requestID = UUID()

    private let session: StationSessionStore
    private let collectionStore: CollectionStore
    private let client: SoundsibleClient
    private let player: PlaybackController
    /// The idle state: what Search shows while the query is empty.
    let discover: DiscoverModel

    init(app: AppModel) {
        self.discover = DiscoverModel(app: app)
        self.session = app.session
        self.collectionStore = app.collectionStore
        self.client = app.client
        self.player = app.player
    }

    // MARK: - The Query

    var searchTerm: String { SearchHistoryPolicy.trimmedQuery(query) }
    var hasCommittedQuery: Bool { SearchHistoryPolicy.committedQuery(searchTerm) != nil }
    var showsDiscover: Bool { discover.supportsDiscovery }
    var supportsYouTubeSearch: Bool { session.capabilities.contains(.youtubeSearchPages) }
    var linkedVideoID: String? { supportsYouTubeSearch ? YouTubeInput.videoID(searchTerm) : nil }
    var usesYouTubeSearch: Bool { supportsYouTubeSearch && (searchesYouTube || linkedVideoID != nil) }

    /// Search history belongs to the credential; `nil` when this station cannot search.
    var historyOwner: String? { session.searchHistoryOwner }

    var lookup: Lookup? {
        guard let term = SearchHistoryPolicy.committedQuery(searchTerm) else { return nil }
        if let linkedVideoID { return Lookup(term: linkedVideoID, mode: .youtubeVideo) }
        guard usesYouTubeSearch else { return Lookup(term: term, mode: .music) }
        guard term == submittedYouTubeTerm else { return nil }
        if let id = YouTubeInput.videoID(term, allowVideoID: true) {
            return Lookup(term: id, mode: .youtubeVideo)
        }
        return Lookup(term: term, mode: .youtube)
    }

    /// The results are still loading for the current lookup.
    var isAwaitingResults: Bool {
        guard let lookup else { return false }
        return loadedLookup != lookup || loading
    }

    var showsSourceSwitcher: Bool {
        (hasCommittedQuery || usesYouTubeSearch || loadedLookup != nil) && linkedVideoID == nil
    }

    func submit() {
        if usesYouTubeSearch { submittedYouTubeTerm = searchTerm }
    }

    func toggleYouTubeSearch() {
        searchesYouTube.toggle()
        submittedYouTubeTerm = usesYouTubeSearch ? searchTerm : nil
    }

    // MARK: - Results

    /// The page as shown: music results narrowed to the chosen category.
    func displayedPage(for lookup: Lookup) -> Page? {
        guard let page else { return nil }
        return lookup.mode == .music ? category.project(page) : page
    }

    /// Records a played search result once the page on screen is the one asked for.
    func notePlayed(_ item: PlayableItem, from page: Page) {
        if page.kind == .search && loadedLookup == lookup {
            player.listening.recordSearchSelection(item)
        }
    }

    func noteOfflinePlayed(_ item: PlayableItem) {
        player.listening.recordSearchSelection(item)
    }

    // MARK: - Offline

    var collection: SyncCollection? { collectionStore.collection }

    var favourites: [PlayableItem] {
        collection?.items(in: .favourites).items ?? []
    }

    func localSongs(matching term: String) -> [PlayableItem] {
        guard let collection else { return [] }
        let normalized = CollectionSearchPolicy.normalize(term)
        return collection.items(in: .allTracks).items.filter {
            CollectionSearchPolicy.normalize("\($0.title) \($0.artist) \($0.album)").contains(normalized)
        }
    }

    // MARK: - Loading

    func load(_ target: Lookup?) async {
        let reqID = UUID()
        requestID = reqID
        guard let target else {
            page = nil
            loadedLookup = nil
            loading = false
            failure = nil
            return
        }
        loading = true
        failure = nil
        defer { if requestID == reqID { loading = false } }
        do {
            if target.mode != .youtube {
                try await Task.sleep(for: .milliseconds(300))
            }
            let fetched = try await client.searchPage(target.term, mode: target.mode)
            guard !Task.isCancelled, requestID == reqID, lookup == target else { return }
            page = fetched
            loadedLookup = target
        } catch {
            guard !Task.isCancelled, requestID == reqID, lookup == target else { return }
            failure = error.localizedDescription
            loadedLookup = target
        }
    }

    func reload() async {
        await load(lookup)
    }
}
