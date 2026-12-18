import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct EntityPageScreen: View {
    let ref: Ref
    let fallbackTitle: String

    @Environment(AppModel.self) private var model

    @State private var page: Page?
    @State private var loading = true
    @State private var nextPageLoading = false
    @State private var failure: String?
    @State private var episodeQuery = ""
    @State private var stationDownloadsOnly = false
    @State private var expandedSections: Set<String> = []
    @State private var interactions = PageInteractionController()
    @State private var requestID = UUID()
    private let design = DesignAppearance()

    var body: some View {
        Group {
            if page?.kind == .show {
                baseScrollView
                    .searchable(
                        text: $episodeQuery,
                        placement: .navigationBarDrawer(displayMode: .always),
                        prompt: Text(StationMessages.main("library.filterLoadedEpisodes"))
                    )
            } else {
                baseScrollView
            }
        }
        .navigationTitle(page?.title ?? fallbackTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if page?.kind == .show {
                ToolbarItem(placement: .topBarTrailing) {
                    Toggle(StationMessages.main("podcastShow.downloadedOnStation"), isOn: $stationDownloadsOnly)
                }
            }
        }
        .task(id: ref) { await load(refresh: false) }
        .artworkAccent(for: page?.header?.artwork)
        .task(id: stationDownloadsOnly) {
            if stationDownloadsOnly { await model.collectionStore.refresh() }
        }
        .refreshable {
            await load(refresh: page?.kind == .show)
            await model.collectionStore.refresh()
        }
        .pageInteractions(interactions)
    }

    private var baseScrollView: some View {
        StationPageScrollView {
            if let page {
                if page.kind == .show {
                    podcastShowContent(page)
                } else {
                    let isCatalogArtist = page.kind == .catalogArtist
                    PageRenderer(
                        page: isCatalogArtist
                            ? page.preview(railLimit: .max, rowLimit: 5, expandedSectionIDs: expandedSections)
                            : page,
                        interactions: interactions,
                        isSectionExpanded: { section in
                            isCatalogArtist ? expandedSections.contains(section.id) : section.layout != .rail
                        },
                        expandableSections: isCatalogArtist
                            ? page.expandableSectionIDs(shelfLimit: 4, rowLimit: 5)
                            : [],
                        onExpandSection: { section, _ in
                            if expandedSections.contains(section.id) {
                                expandedSections.remove(section.id)
                            } else {
                                expandedSections.insert(section.id)
                            }
                        },
                        onAfterCommand: {
                            await load(refresh: false)
                        }
                    )
                }

                if page.partial {
                    NoticeBanner(tone: .warning, message: StationMessages.shell("common.loadFailed"))
                        .padding(.horizontal, design.density.gutter)
                }

                if page.cursor != nil {
                    Button(
                        page.kind == .show
                            ? StationMessages.main("podcastShow.loadMore")
                            : StationMessages.shell("searchHome.seeAll")
                    ) {
                        Task { await loadNextPage() }
                    }
                    .buttonStyle(.bordered)
                    .disabled(nextPageLoading)
                    .padding(.horizontal, design.density.gutter)
                }
            } else if loading {
                PageSkeletonPlaceholder(layouts: [.hero, .rows(count: 6)], showFirstHeader: false)
            } else if let failure {
                LoadFailureView(message: failure) {
                    Task { await load(refresh: false) }
                }
            }
        }
    }

    @ViewBuilder
    private func podcastShowContent(_ page: Page) -> some View {
        let filtered = PodcastShowFilter(
            page: page,
            query: episodeQuery,
            downloadedOnly: stationDownloadsOnly,
            stationEpisodeGUIDs: stationDownloadsOnly ? (model.collectionStore.collection?.stationPodcastEpisodeGUIDs ?? []) : []
        )
        PageRenderer(page: filtered.page, interactions: interactions, onAfterCommand: {
            await load(refresh: true)
        })
        switch filtered.emptyState {
        case .noEpisodes:
            ContentUnavailableView(StationMessages.main("podcastShow.empty"), systemImage: "headphones")
        case .noDownloads:
            ContentUnavailableView {
                Label(StationMessages.main("podcastShow.noDownloaded"), systemImage: "arrow.down.circle")
            } description: {
                EmptyView()
            } actions: {
                Button(StationMessages.main("podcastShow.showAll")) {
                    stationDownloadsOnly = false
                }
            }
        case .noMatches:
            ContentUnavailableView(StationMessages.main("library.noCollectionMatches"), systemImage: "magnifyingglass")
        case nil:
            EmptyView()
        }
    }

    private func load(refresh: Bool) async {
        let currentRequest = UUID()
        requestID = currentRequest
        if page == nil || refresh { loading = true }
        failure = nil
        defer { if requestID == currentRequest { loading = false } }
        do {
            let fetched = try await model.client.page(ref: ref, refresh: refresh)
            guard !Task.isCancelled, requestID == currentRequest else { return }
            page = fetched
        } catch {
            guard !Task.isCancelled, requestID == currentRequest else { return }
            failure = error.localizedDescription
        }
    }

    private func loadNextPage() async {
        guard !nextPageLoading, let initial = page, let pageRef = initial.ref, let cursor = initial.cursor else { return }
        nextPageLoading = true
        defer { nextPageLoading = false }
        do {
            let next = try await model.client.page(ref: pageRef, cursor: cursor)
            guard page == initial else { return }
            page = initial.appending(next)
        } catch {
            interactions.actionFailure = error.localizedDescription
        }
    }
}
