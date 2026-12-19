import Foundation
import SoundsibleContract
import SoundsibleCore

/// Podcasts: the directory page for the typed query, country and category,
/// the shows you follow, and the country choice that scopes both.
@MainActor
@Observable
final class PodcastsModel {
    struct Request: Equatable {
        let owner: AccountScope
        let query: String
        let country: String?
        let genre: String?
        let revision: UUID
        let countryRevision: UUID
    }

    /// What the page says to show under its sections.
    enum Status: Equatable {
        case retry(String)
        case note(String)
    }

    var query = ""
    var genre: String?
    private(set) var country: String?
    private(set) var page: Page?
    private(set) var followed: Page?
    private(set) var loading = false
    private(set) var countryFailure: String?
    private var settledRequest: Request?
    private var failedRequest: Request?
    @ObservationIgnored private var activeLoad = UUID()
    @ObservationIgnored private var pendingPage: Task<Page, Error>?

    private let session: StationSessionStore
    private let accountSettings: AccountSettingsStore
    private let client: SoundsibleClient

    init(app: AppModel) {
        self.session = app.session
        self.accountSettings = app.accountSettings
        self.client = app.client
    }

    // MARK: - The Request

    var request: Request? {
        guard let owner = session.podcastDirectoryScope else { return nil }
        return Request(
            owner: owner,
            query: query.trimmingCharacters(in: .whitespacesAndNewlines),
            country: country,
            genre: genre,
            revision: accountSettings.podcastDirectoryRevision,
            countryRevision: accountSettings.podcastCountryRevision
        )
    }

    var isSearching: Bool { request?.query.isEmpty == false }
    var countryRevision: UUID { accountSettings.podcastCountryRevision }
    var isSavingCountry: Bool { accountSettings.isSavingPodcastCountry }

    /// The page, once it answers the request now on screen.
    var currentPage: Page? {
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

    var failed: Bool {
        failedRequest != nil && failedRequest == request
    }

    /// Whether the page that loaded left a directory section out.
    var searchUnavailableWithoutResults: Bool {
        guard let currentPage else { return false }
        return currentPage.podcasts?.unavailable.contains("search") == true
            && !hasCards(in: currentPage, section: "search")
    }

    var genres: [PodcastGenre] { currentPage?.podcasts?.genres ?? [] }

    func selectedCountry(from pageCountry: String) -> String {
        if let country { return country }
        if settledRequest?.countryRevision != accountSettings.podcastCountryRevision,
           let changed = accountSettings.changedPodcastCountry {
            return changed
        }
        return pageCountry
    }

    // MARK: - Status

    /// The retry rows and the empty note under the page's sections.
    func status(for page: Page) -> [Status] {
        var result: [Status] = []
        let unavailable = page.podcasts?.unavailable ?? []
        if unavailable.contains("top_shows") {
            result.append(.retry(StationMessages.main("podcasts.chartFailed")))
        }
        if unavailable.contains("top_episodes") {
            result.append(.retry(StationMessages.main("podcasts.episodesFailed")))
        }
        if unavailable.contains(where: { $0 != "top_shows" && $0 != "top_episodes" })
            || (page.partial && unavailable.isEmpty) {
            result.append(.retry(StationMessages.shell("common.loadFailed")))
        }
        if unavailable.isEmpty, !page.partial, !loading, !failed {
            if isSearching {
                if !hasCards(in: page, section: "search") { result.append(.note(StationMessages.main("podcasts.noResults"))) }
            } else if genre != nil {
                if !hasCards(in: page, section: "top_shows") && !hasCards(in: page, section: "top_episodes") {
                    result.append(.note(StationMessages.main("podcasts.noCategoryResults")))
                }
            } else if page.sections.allSatisfy({ $0.cards.isEmpty }) {
                result.append(.note(StationMessages.main("podcasts.hint")))
            }
        }
        return result
    }

    private func hasCards(in page: Page, section id: String) -> Bool {
        page.sections.contains { $0.id == id && !$0.cards.isEmpty }
    }

    // MARK: - Country

    func chooseCountry(_ selected: String) async {
        guard !accountSettings.isSavingPodcastCountry, let request, let details = page?.podcasts,
              details.countries.contains(selected), selected != selectedCountry(from: details.country) else { return }
        countryFailure = nil
        if session.canWriteLibrary {
            do {
                try await accountSettings.updatePodcastCountry(selected, scope: request.owner)
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled && request.owner == session.podcastDirectoryScope {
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

    // MARK: - Loading

    /// Loads when the request changed since the last answer; otherwise stops
    /// any load still running for an older one.
    func loadIfNeeded() async {
        guard let request, request != settledRequest else {
            pendingPage?.cancel()
            return
        }
        await load(request, debounced: !request.query.isEmpty)
    }

    func reload() async {
        guard let request else { return }
        await load(request)
    }

    private func load(_ request: Request, debounced: Bool = false) async {
        guard request == self.request, let station = session.pairedConnection else { return }
        let loadID = UUID()
        pendingPage?.cancel()
        let client = self.client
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
