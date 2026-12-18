import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct SearchScreen: View {
    @State private var model: SearchModel
    @State private var interactions = PageInteractionController()
    private let design = DesignAppearance()

    init(model: SearchModel) {
        _model = State(initialValue: model)
    }

    var body: some View {
        let content = StationPageScrollView {
            if let lookup = model.lookup {
                if model.isAwaitingResults {
                    PageSkeletonPlaceholder(layouts: [.rows(count: 6)], showFirstHeader: false)
                } else if let failure = model.failure {
                    offlineSearchResults(term: lookup.term, stationFailure: failure)
                } else if let filtered = model.displayedPage(for: lookup) {
                    if filtered.sections.isEmpty {
                        noResults(for: lookup)
                    } else {
                        PageRenderer(
                            page: filtered,
                            interactions: interactions,
                            isSectionExpanded: { _ in model.category != .all },
                            searchCategory: $model.category,
                            listeningSource: "search",
                            onBeforePlayCard: { item in
                                model.notePlayed(item, from: filtered)
                            }
                        )
                    }
                }
            } else if model.usesYouTubeSearch, model.hasCommittedQuery {
                Text(StationMessages.native("search.submitYouTube"))
                    .font(design.font(.body))
                    .foregroundStyle(design.palette.inkSecondary.swiftUIColor)
                    .padding(.horizontal, design.density.gutter)
            } else if model.showsDiscover {
                DiscoverContent(model: model.discover, interactions: interactions)
                if model.discover.failedWithoutPage {
                    offlineIdleView
                }
            } else {
                offlineIdleView
            }

            if model.supportsYouTubeSearch {
                searchSourceSwitcher
                    .padding(.horizontal, design.density.gutter)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if model.lookup?.mode == .music {
                MusicSearchCategoryPicker(selection: $model.category)
                    .padding(.vertical, design.density.spaceSm)
                    .background(.bar)
            }
        }

        Group {
            if let owner = model.historyOwner {
                SearchHistoryView(
                    owner: owner,
                    query: $model.query,
                    recordsMusic: !model.usesYouTubeSearch,
                    prompt: model.usesYouTubeSearch
                        ? StationMessages.main("search.searchInYt")
                        : StationMessages.shell("search.placeholder"),
                    submit: { model.submit() }
                ) {
                    content
                }
            } else {
                content
                    .searchable(
                        text: $model.query,
                        placement: .navigationBarDrawer(displayMode: .always),
                        prompt: Text(StationMessages.shell("search.placeholder"))
                    )
            }
        }
        .navigationTitle(StationMessages.native("nav.search"))
        .navigationBarTitleDisplayMode(.large)
        .task(id: model.lookup) {
            await model.load(model.lookup)
        }
        .safeAreaInset(edge: .bottom) {
            if model.lookup == nil { DiscoverUndoBar(model: model.discover) }
        }
        .pageInteractions(interactions)
        .refreshable {
            if model.lookup == nil {
                await model.discover.load(refresh: true)
            } else {
                await model.reload()
            }
        }
    }

    private func noResults(for lookup: SearchModel.Lookup) -> some View {
        EmptyState(
            icon: .search,
            title: StationMessages.main(lookup.mode == .music ? "search.catalogNoResults" : "search.ytNoResults")
        )
        .padding(.top, design.density.space2xl)
    }

    @ViewBuilder
    private var offlineIdleView: some View {
        if model.collection != nil {
            let favs = model.favourites
            if !favs.isEmpty {
                TrackListSection(
                    title: StationMessages.shell("nav.favourites"),
                    items: favs,
                    limit: 8,
                    interactions: interactions
                )
                .padding(.horizontal, design.density.gutter)
            } else {
                searchIdleEmptyView
            }
        } else {
            searchIdleEmptyView
        }
    }

    private var searchIdleEmptyView: some View {
        EmptyState(
            icon: .search,
            title: StationMessages.native("nav.search"),
            message: StationMessages.shell("search.placeholder")
        )
    }

    @ViewBuilder
    private func offlineSearchResults(term: String, stationFailure: String) -> some View {
        if model.collection != nil {
            let localSongs = model.localSongs(matching: term)
            VStack(alignment: .leading, spacing: 12) {
                RetryNoticeBanner(message: stationFailure, gutterPadded: false) {
                    Task { await model.reload() }
                }
                if localSongs.isEmpty {
                    EmptyState(icon: .search, title: StationMessages.main("search.catalogNoResults"))
                } else {
                    TrackListSection(
                        title: StationMessages.main("library.songs"),
                        items: localSongs,
                        listeningSource: "search",
                        limit: 40,
                        interactions: interactions,
                        onBeforePlay: { model.noteOfflinePlayed($0) }
                    )
                }
            }
            .padding(.horizontal, design.density.gutter)
        } else {
            RetryNoticeBanner(tone: .danger, message: stationFailure) {
                Task { await model.reload() }
            }
        }
    }

    @ViewBuilder
    private var searchSourceSwitcher: some View {
        if model.showsSourceSwitcher {
            ActionButton(StationMessages.main(model.usesYouTubeSearch ? "search.backToMusic" : "search.searchInYt")) {
                model.toggleYouTubeSearch()
            }
        }
    }
}
