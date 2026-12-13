import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct PodcastsTabScreen: View {
    private struct Request: Equatable {
        let owner: String
        let query: String
        let country: String?
        let genre: String?
        let revision: UUID
        let countryRevision: UUID
    }

    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var country: String?
    @State private var genre: String?
    @State private var page: Page?
    @State private var followed: Page?
    @State private var settledRequest: Request?
    @State private var activeLoad = UUID()
    @State private var pendingPage: Task<Page, Error>?
    @State private var loading = false
    @State private var failedRequest: Request?
    @State private var countryFailure: String?
    @State private var interactions = PageInteractionController()
    private let design = DesignAppearance()

    private var request: Request? {
        guard let owner = model.podcastDirectoryOwner else { return nil }
        return Request(
            owner: owner,
            query: query.trimmingCharacters(in: .whitespacesAndNewlines),
            country: country,
            genre: genre,
            revision: model.podcastDirectoryRevision,
            countryRevision: model.podcastCountryRevision
        )
    }

    private var currentPage: Page? {
        guard let request, let settledRequest,
              request.owner == settledRequest.owner,
              request.query == settledRequest.query,
              request.country == settledRequest.country,
              request.genre == settledRequest.genre,
              request.countryRevision == settledRequest.countryRevision else {
            return nil
        }
        return page
    }

    private var failed: Bool {
        failedRequest != nil && failedRequest == request
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                StationUpdateBanner()
                    .padding(.horizontal, design.density.gutter)

                filters

                if let countryFailure {
                    NoticeBanner(tone: .warning, message: countryFailure)
                        .padding(.horizontal, design.density.gutter)
                }

                if let currentPage {
                    PageRenderer(page: currentPage, interactions: interactions, onAfterCommand: {
                        await reload()
                    })
                    if !failed { status(for: currentPage) }
                    if currentPage.podcasts?.unavailable.contains("search") == true,
                       !hasCards(in: currentPage, section: "search"), let followed {
                        PageRenderer(page: followed, interactions: interactions)
                    }
                } else if let followed {
                    PageRenderer(page: followed, interactions: interactions)
                }

                if loading {
                    SkeletonSection(layout: .rail(count: 4), loadingLabel: StationMessages.shell("common.loading"))
                        .padding(.horizontal, design.density.gutter)
                } else if failed {
                    retryRow(StationMessages.shell("common.loadFailed"))
                }
            }
            .padding(.vertical, 12)
        }
        .navigationTitle(StationMessages.main("nav.podcasts"))
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink(
                    value: AppDestination.librarySection(
                        id: "station-podcasts",
                        title: StationMessages.main("podcastShow.downloadedOnStation")
                    )
                ) {
                    Label(StationMessages.main("podcastShow.downloadedOnStation"), systemImage: "arrow.down.circle")
                }
            }
        }
        .searchable(text: $query, prompt: Text(StationMessages.main("podcasts.searchPlaceholder")))
        .onChange(of: model.podcastCountryRevision) { genre = nil }
        .task(id: request) {
            guard let request, request != settledRequest else {
                pendingPage?.cancel()
                return
            }
            await load(request, debounced: !request.query.isEmpty)
        }
        .refreshable { await reload() }
        .pageInteractions(interactions)
    }

    @ViewBuilder
    private var filters: some View {
        if let details = page?.podcasts {
            HStack {
                if !details.countries.isEmpty {
                    PodcastCountryPicker(
                        countries: details.countries,
                        country: Binding(
                            get: { selectedCountry(from: details.country) },
                            set: { selected in Task { await chooseCountry(selected) } }
                        )
                    )
                    .disabled(model.isSavingPodcastCountry)
                }
                Spacer()
                let genres = currentPage?.podcasts?.genres ?? []
                if request?.query.isEmpty == true, !genres.isEmpty || genre != nil {
                    Picker(StationMessages.main("podcasts.category"), selection: $genre) {
                        Text(StationMessages.main("podcasts.allCategories")).tag(nil as String?)
                        ForEach(genres, id: \.id) { value in
                            Text(value.name).tag(Optional(value.id))
                        }
                        if let genre, !genres.contains(where: { $0.id == genre }) {
                            Text(StationMessages.main("podcasts.category")).tag(Optional(genre))
                        }
                    }
                }
            }
            .pickerStyle(.menu)
            .padding(.horizontal, design.density.gutter)
        }
    }

    private func selectedCountry(from pageCountry: String) -> String {
        if let country { return country }
        if settledRequest?.countryRevision != model.podcastCountryRevision,
           let changed = model.changedPodcastCountry {
            return changed
        }
        return pageCountry
    }

    @ViewBuilder
    private func status(for page: Page) -> some View {
        let unavailable = page.podcasts?.unavailable ?? []
        if unavailable.contains("top_shows") {
            retryRow(StationMessages.main("podcasts.chartFailed"))
        }
        if unavailable.contains("top_episodes") {
            retryRow(StationMessages.main("podcasts.episodesFailed"))
        }
        if unavailable.contains(where: { $0 != "top_shows" && $0 != "top_episodes" })
            || (page.partial && unavailable.isEmpty) {
            retryRow(StationMessages.shell("common.loadFailed"))
        }
        if unavailable.isEmpty, !page.partial, !loading, !failed {
            if let request, !request.query.isEmpty {
                if !hasCards(in: page, section: "search") { emptyNote("podcasts.noResults") }
            } else if genre != nil {
                if !hasCards(in: page, section: "top_shows") && !hasCards(in: page, section: "top_episodes") {
                    emptyNote("podcasts.noCategoryResults")
                }
            } else if page.sections.allSatisfy({ $0.cards.isEmpty }) {
                emptyNote("podcasts.hint")
            }
        }
    }

    private func hasCards(in page: Page, section id: String) -> Bool {
        page.sections.contains { $0.id == id && !$0.cards.isEmpty }
    }

    private func emptyNote(_ key: String) -> some View {
        Text(StationMessages.main(key))
            .foregroundStyle(.secondary)
            .padding(.horizontal, design.density.gutter)
    }

    private func retryRow(_ message: String) -> some View {
        NoticeBanner(tone: .warning, message: message, actionTitle: StationMessages.shell("common.retry")) {
            Task { await reload() }
        }
        .padding(.horizontal, design.density.gutter)
    }

    private func chooseCountry(_ selected: String) async {
        guard !model.isSavingPodcastCountry, let request, let details = page?.podcasts,
              details.countries.contains(selected), selected != selectedCountry(from: details.country) else { return }
        countryFailure = nil
        if model.canWriteLibrary {
            do {
                try await model.updatePodcastCountry(selected, owner: request.owner)
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled && request.owner == model.podcastDirectoryOwner {
                    countryFailure = StationMessages.shell("settings.toast.notSaved")
                }
                return
            }
            country = nil
        } else {
            country = selected
        }
        genre = nil
    }

    private func reload() async {
        guard let request else { return }
        await load(request)
    }

    private func load(_ request: Request, debounced: Bool = false) async {
        guard request == self.request, case let .paired(station) = model.phase else { return }
        let loadID = UUID()
        pendingPage?.cancel()
        let client = model.client
        let pending = Task {
            if debounced { try await Task.sleep(for: .milliseconds(300)) }
            return try await client.podcastsPage(
                query: request.query,
                country: request.country,
                genre: request.query.isEmpty ? request.genre : nil,
                using: station
            )
        }
        activeLoad = loadID
        pendingPage = pending
        loading = true
        failedRequest = nil
        defer {
            if activeLoad == loadID {
                pendingPage = nil
                loading = false
            }
        }
        do {
            let response = try await withTaskCancellationHandler(
                operation: { try await pending.value },
                onCancel: { pending.cancel() }
            )
            guard !Task.isCancelled, !pending.isCancelled, activeLoad == loadID, request == self.request else { return }
            if request.query.isEmpty {
                followed = response.sections.first(where: { $0.id == "followed" }).map { section in
                    var snapshot = response
                    snapshot.sections = [section]
                    return snapshot
                }
            }
            page = response
            settledRequest = request
        } catch {
            guard !Task.isCancelled, !pending.isCancelled, activeLoad == loadID, request == self.request else { return }
            failedRequest = request
        }
    }
}
