import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct SearchScreen: View {
    private struct SearchLookup: Equatable {
        let term: String
        let mode: SearchMode
    }

    @Environment(AppModel.self) private var model
    @Environment(PlayerModel.self) private var player
    @Environment(OfflineStore.self) private var offline

    @State private var query = ""
    @State private var category = MusicSearchCategory.all
    @State private var searchesYouTube = false
    @State private var submittedYouTubeTerm: String?
    @State private var page: Page?
    @State private var loadedLookup: SearchLookup?
    @State private var loading = false
    @State private var failure: String?
    @State private var requestID = UUID()
    @State private var interactions = PageInteractionController()
    private let design = DesignAppearance()

    private var searchTerm: String { SearchHistoryPolicy.trimmedQuery(query) }
    private var supportsYouTubeSearch: Bool { model.capabilities.contains(.youtubeSearchPages) }
    private var linkedVideoID: String? { supportsYouTubeSearch ? YouTubeInput.videoID(searchTerm) : nil }
    private var usesYouTubeSearch: Bool { supportsYouTubeSearch && (searchesYouTube || linkedVideoID != nil) }

    private var lookup: SearchLookup? {
        guard let term = SearchHistoryPolicy.committedQuery(searchTerm) else { return nil }
        if let linkedVideoID { return SearchLookup(term: linkedVideoID, mode: .youtubeVideo) }
        guard usesYouTubeSearch else { return SearchLookup(term: term, mode: .music) }
        guard term == submittedYouTubeTerm else { return nil }
        if let id = YouTubeInput.videoID(term, allowVideoID: true) {
            return SearchLookup(term: id, mode: .youtubeVideo)
        }
        return SearchLookup(term: term, mode: .youtube)
    }

    var body: some View {
        let content = ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                StationUpdateBanner()
                    .padding(.horizontal, design.density.gutter)

                if let lookup {
                    if loadedLookup != lookup || loading {
                        SkeletonSection(layout: .rows(count: 6), loadingLabel: StationMessages.shell("common.loading"))
                            .padding(.horizontal, design.density.gutter)
                    } else if let failure {
                        offlineSearchResults(term: lookup.term, stationFailure: failure)
                    } else if let page {
                        let filtered = lookup.mode == .music ? category.project(page) : page
                        if filtered.sections.isEmpty {
                            ContentUnavailableView.search(text: searchTerm)
                        } else {
                            PageRenderer(
                                page: filtered,
                                interactions: interactions,
                                searchCategory: $category,
                                onPlayCardItem: { item, section, index, _ in
                                    playSearchResult(item: item, section: section, index: index, page: filtered, lookup: lookup)
                                }
                            )
                        }
                    }
                } else if usesYouTubeSearch, SearchHistoryPolicy.committedQuery(searchTerm) != nil {
                    Text(StationMessages.native("search.submitYouTube"))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, design.density.gutter)
                } else {
                    offlineIdleView
                }

                if supportsYouTubeSearch {
                    searchSourceSwitcher
                        .padding(.horizontal, design.density.gutter)
                }
            }
            .padding(.vertical, 12)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if lookup?.mode == .music {
                MusicSearchCategoryPicker(selection: $category)
                    .padding(.vertical, 8)
                    .background(.bar)
            }
        }

        Group {
            if let owner = model.searchHistoryOwner {
                SearchHistoryView(
                    owner: owner,
                    query: $query,
                    recordsMusic: !usesYouTubeSearch,
                    prompt: usesYouTubeSearch
                        ? StationMessages.main("search.searchInYt")
                        : StationMessages.shell("search.placeholder"),
                    submit: { if usesYouTubeSearch { submittedYouTubeTerm = searchTerm } }
                ) {
                    content
                }
            } else {
                content
                    .searchable(
                        text: $query,
                        placement: .navigationBarDrawer(displayMode: .always),
                        prompt: Text(StationMessages.shell("search.placeholder"))
                    )
            }
        }
        .navigationTitle(StationMessages.native("nav.search"))
        .navigationBarTitleDisplayMode(.large)
        .onChange(of: searchTerm) { _, term in
            if submittedYouTubeTerm != term { submittedYouTubeTerm = nil }
        }
        .task(id: lookup) {
            await loadSearch(for: lookup)
        }
        .pageInteractions(interactions)
    }

    @ViewBuilder
    private var offlineIdleView: some View {
        if let collection = model.collection {
            let favs = collection.items(for: "favourites").items.prefix(8)
            if !favs.isEmpty {
                SectionView(title: StationMessages.shell("nav.favourites")) {
                    LazyVStack(spacing: 8) {
                        ForEach(Array(favs.enumerated()), id: \.offset) { idx, item in
                            SongRowView(
                                item: item,
                                isPlaying: player.current?.id == item.id,
                                isDownloaded: offline.isAvailableOffline(item),
                                onTap: { Task { try? await player.playCollection(Array(favs), startingAt: idx) } }
                            ) {
                                AnyView(PlaybackRequestActions(item: item, actions: [.playNext, .addToQueue]))
                            }
                        }
                    }
                }
                .padding(.horizontal, design.density.gutter)
            } else {
                ContentUnavailableView(
                    StationMessages.native("nav.search"),
                    systemImage: "magnifyingglass",
                    description: Text(StationMessages.shell("search.placeholder"))
                )
            }
        } else {
            ContentUnavailableView(
                StationMessages.native("nav.search"),
                systemImage: "magnifyingglass",
                description: Text(StationMessages.shell("search.placeholder"))
            )
        }
    }

    @ViewBuilder
    private func offlineSearchResults(term: String, stationFailure: String) -> some View {
        if let collection = model.collection {
            let normalized = CollectionSearchPolicy.normalize(term)
            let localSongs = collection.items(for: "all-tracks").items.filter {
                CollectionSearchPolicy.normalize("\($0.title) \($0.artist) \($0.album)").contains(normalized)
            }
            VStack(alignment: .leading, spacing: 12) {
                NoticeBanner(tone: .warning, message: stationFailure, actionTitle: StationMessages.shell("common.retry")) {
                    Task { await loadSearch(for: lookup) }
                }
                if localSongs.isEmpty {
                    ContentUnavailableView.search(text: searchTerm)
                } else {
                    SectionView(title: StationMessages.main("library.songs")) {
                        LazyVStack(spacing: 8) {
                            ForEach(Array(localSongs.prefix(40).enumerated()), id: \.offset) { idx, item in
                                SongRowView(
                                    item: item,
                                    isPlaying: player.current?.id == item.id,
                                    isDownloaded: offline.isAvailableOffline(item),
                                    onTap: {
                                        player.recordSearchSelection(item)
                                        Task { try? await player.playCollection(localSongs, startingAt: idx, listeningSource: "search") }
                                    }
                                ) {
                                    AnyView(PlaybackRequestActions(item: item, actions: [.playNext, .addToQueue]))
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, design.density.gutter)
        } else {
            NoticeBanner(tone: .danger, message: stationFailure, actionTitle: StationMessages.shell("common.retry")) {
                Task { await loadSearch(for: lookup) }
            }
            .padding(.horizontal, design.density.gutter)
        }
    }

    @ViewBuilder
    private var searchSourceSwitcher: some View {
        let showsToggle = SearchHistoryPolicy.committedQuery(searchTerm) != nil
            || usesYouTubeSearch || loadedLookup != nil
        if showsToggle && linkedVideoID == nil {
            Button(StationMessages.main(usesYouTubeSearch ? "search.backToMusic" : "search.searchInYt")) {
                searchesYouTube.toggle()
                if usesYouTubeSearch {
                    submittedYouTubeTerm = searchTerm
                } else {
                    submittedYouTubeTerm = nil
                }
            }
            .buttonStyle(.bordered)
        }
    }

    private func playSearchResult(
        item: CarItem,
        section: PageSection,
        index: Int,
        page: Page,
        lookup: SearchLookup
    ) {
        // I43: Preserve passive recommendation learning from search selections.
        if page.kind == .search && loadedLookup == lookup {
            player.recordSearchSelection(item)
        }
        Task {
            do {
                if page.sectionPlaysAsContext(section.id) {
                    try await player.play(cards: section.cards, startingAt: index, title: page.title, podcastShow: page.show)
                } else {
                    try await player.playCollection([item], startingAt: 0, listeningSource: "search")
                }
            } catch {
                interactions.actionFailure = error.localizedDescription
            }
        }
    }

    private func loadSearch(for target: SearchLookup?) async {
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
            let fetched = try await model.client.searchPage(target.term, mode: target.mode)
            guard !Task.isCancelled, requestID == reqID, lookup == target else { return }
            page = fetched
            loadedLookup = target
        } catch {
            guard !Task.isCancelled, requestID == reqID, lookup == target else { return }
            failure = error.localizedDescription
            loadedLookup = target
        }
    }
}
