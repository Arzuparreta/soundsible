import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct EntityPageScreen: View {
    let ref: Ref
    let fallbackTitle: String

    @Environment(AppModel.self) private var model
    @Environment(PlayerModel.self) private var player

    @State private var page: Page?
    @State private var loading = true
    @State private var nextPageLoading = false
    @State private var failure: String?
    @State private var accentSeed: SRGBColor?
    @State private var episodeQuery = ""
    @State private var stationDownloadsOnly = false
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
        .task(id: page?.header?.artwork) {
            accentSeed = nil
            if let path = page?.header?.artwork {
                accentSeed = await player.artworkSeed(for: path)
            }
        }
        .task(id: stationDownloadsOnly) {
            if stationDownloadsOnly { await model.refreshCollection() }
        }
        .refreshable {
            await load(refresh: page?.kind == .show)
            await model.refreshCollection()
        }
        .pageInteractions(interactions)
    }

    private var baseScrollView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                StationUpdateBanner()
                    .padding(.horizontal, design.density.gutter)

                if let page {
                    if page.kind == .show {
                        podcastShowContent(page)
                    } else {
                        PageRenderer(page: page, interactions: interactions, accentSeed: accentSeed, onAfterCommand: {
                            await load(refresh: false)
                        })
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
                    VStack(spacing: 18) {
                        SkeletonSection(layout: .hero, showHeader: false, loadingLabel: StationMessages.shell("common.loading"))
                        SkeletonSection(layout: .rows(count: 6), loadingLabel: StationMessages.shell("common.loading"))
                    }
                    .padding(.horizontal, design.density.gutter)
                } else if let failure {
                    VStack(spacing: 12) {
                        ContentUnavailableView(
                            StationMessages.shell("common.loadFailed"),
                            systemImage: "wifi.exclamationmark",
                            description: Text(failure)
                        )
                        Button(StationMessages.shell("common.retry")) {
                            Task { await load(refresh: false) }
                        }
                    }
                }
            }
            .padding(.vertical, 12)
        }
    }

    @ViewBuilder
    private func podcastShowContent(_ page: Page) -> some View {
        let filtered = PodcastShowFilter(
            page: page,
            query: episodeQuery,
            downloadedOnly: stationDownloadsOnly,
            stationEpisodeGUIDs: stationDownloadsOnly ? (model.collection?.stationPodcastEpisodeGUIDs ?? []) : []
        )
        PageRenderer(page: filtered.page, interactions: interactions, accentSeed: accentSeed, onAfterCommand: {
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
