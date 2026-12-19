import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

/// An entity page for a route: builds its model from the app.
struct EntityPageScreen: View {
    let ref: Ref
    let fallbackTitle: String

    @Environment(AppModel.self) private var app

    var body: some View {
        ScreenHost(make: { EntityPageModel(ref: ref, fallbackTitle: fallbackTitle, app: app) }) {
            EntityPageContent(model: $0)
        }
        .id(ref)
    }
}

/// Hero, actions and the page's own sections, drawn by the shared page
/// renderer.
struct EntityPageContent: View {
    @State private var model: EntityPageModel
    @State private var interactions = PageInteractionController()
    @State private var decodeBudget = ArtworkDecodeBudget(limit: 6)
    private let design = DesignAppearance()

    init(model: EntityPageModel) {
        _model = State(initialValue: model)
    }

    var body: some View {
        Group {
            if model.isShow {
                scrollContent
                    .searchable(
                        text: $model.episodeQuery,
                        placement: .navigationBarDrawer(displayMode: .always),
                        prompt: Text(StationMessages.main("library.filterLoadedEpisodes"))
                    )
            } else {
                scrollContent
            }
        }
        .soundsibleCanvas()
        .navigationTitle(model.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if model.isShow {
                ToolbarItem(placement: .topBarTrailing) {
                    Toggle(StationMessages.main("podcastShow.downloadedOnStation"), isOn: $model.stationDownloadsOnly)
                }
            }
        }
        .task(id: model.ref) { await model.load(refresh: false) }
        .artworkAccent(for: model.page?.header?.artwork)
        .task(id: model.stationDownloadsOnly) { await model.stationDownloadsFilterChanged() }
        .refreshable { await model.refresh() }
        .pageInteractions(interactions)
        .artworkDecodeBudget(decodeBudget)
    }

    private var scrollContent: some View {
        StationPageScrollView {
            if let page = model.displayPage {
                if model.isShow {
                    podcastShowContent
                } else {
                    PageRenderer(
                        page: page,
                        interactions: interactions,
                        isSectionExpanded: { model.isSectionExpanded($0) },
                        expandableSections: model.expandableSections,
                        onExpandSection: { section, _ in model.toggleSection(section) },
                        onAfterCommand: { await model.load(refresh: false) }
                    )
                }

                if page.partial {
                    NoticeBanner(tone: .warning, message: StationMessages.shell("common.loadFailed"))
                        .padding(.horizontal, design.density.gutter)
                }

                if model.page?.cursor != nil {
                    ActionButton(
                        model.isShow ? StationMessages.main("podcastShow.loadMore") : StationMessages.shell("searchHome.seeAll"),
                        isLoading: model.nextPageLoading
                    ) {
                        Task { interactions.actionFailure = await model.loadNextPage() }
                    }
                    .padding(.horizontal, design.density.gutter)
                }
            } else if model.loading {
                EntityPageSkeleton()
            } else if let failure = model.failure {
                EmptyState(
                    icon: .refresh,
                    title: StationMessages.shell("common.loadFailed"),
                    message: failure,
                    actionTitle: StationMessages.shell("common.retry")
                ) {
                    Task { await model.load(refresh: false) }
                }
            }
        }
    }

    @ViewBuilder
    private var podcastShowContent: some View {
        if let filtered = model.showFilter {
            PageRenderer(page: filtered.page, interactions: interactions, onAfterCommand: {
                await model.load(refresh: true)
            })
            switch filtered.emptyState {
            case .noEpisodes:
                EmptyState(icon: .source, title: StationMessages.main("podcastShow.empty"))
            case .noDownloads:
                EmptyState(
                    icon: .download,
                    title: StationMessages.main("podcastShow.noDownloaded"),
                    actionTitle: StationMessages.main("podcastShow.showAll")
                ) {
                    model.stationDownloadsOnly = false
                }
            case .noMatches:
                EmptyState(icon: .search, title: StationMessages.main("library.noCollectionMatches"))
            case nil:
                EmptyView()
            }
        }
    }
}

/// The loading state of an entity page, in the loaded page's geometry.
struct EntityPageSkeleton: View {
    private let design = DesignAppearance()

    var body: some View {
        VStack(alignment: .leading, spacing: design.density.spaceLg) {
            SkeletonHero()
            SkeletonSection(
                layout: .rows(count: 6), showHeader: false,
                loadingLabel: StationMessages.shell("common.loading")
            )
        }
        .padding(.horizontal, design.density.gutter)
    }
}
