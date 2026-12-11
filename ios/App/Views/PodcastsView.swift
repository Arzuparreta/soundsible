import SoundsibleContract
import SoundsibleCore
import SwiftUI

struct PodcastsView<Content: View>: View {
    private struct Request: Equatable {
        let owner: String
        let query: String
        let country: String?
        let genre: String?
        let revision: UUID
        let countryRevision: UUID
    }

    @Environment(AppModel.self) private var model
    @Environment(\.locale) private var locale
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
    @State private var savingCountry = false
    @State private var countryFailure: String?
    @State private var countryRevision = UUID()

    @ViewBuilder let content: (Page) -> Content

    private var request: Request? {
        guard let owner = model.podcastDirectoryOwner else { return nil }
        return Request(
            owner: owner, query: query.trimmingCharacters(in: .whitespacesAndNewlines),
            country: country, genre: genre, revision: model.podcastDirectoryRevision,
            countryRevision: countryRevision
        )
    }

    private var currentPage: Page? {
        guard let request, let settledRequest,
              request.owner == settledRequest.owner, request.query == settledRequest.query,
              request.country == settledRequest.country, request.genre == settledRequest.genre else { return nil }
        return page
    }

    private var failed: Bool {
        failedRequest != nil && failedRequest == request
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                filters
                if let countryFailure {
                    Text(countryFailure)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if let currentPage {
                    content(currentPage)
                    if !failed { status(for: currentPage) }
                    if currentPage.podcasts?.unavailable.contains("search") == true,
                       !hasCards(in: currentPage, section: "search"), let followed {
                        content(followed)
                    }
                } else if let followed {
                    content(followed)
                }
                if loading {
                    ProgressView().padding()
                } else if failed {
                    retryRow(StationMessages.shell("common.loadFailed"))
                }
            }
            .padding(.vertical, 12)
        }
        .navigationTitle(StationMessages.main("nav.podcasts"))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: Text(StationMessages.main("podcasts.searchPlaceholder")))
        .task(id: request) {
            guard let request, request != settledRequest else {
                pendingPage?.cancel()
                return
            }
            await load(request, debounced: !request.query.isEmpty)
        }
        .refreshable { await reload() }
    }

    @ViewBuilder
    private var filters: some View {
        if let details = page?.podcasts {
            HStack {
                if !details.countries.isEmpty {
                    Picker(StationMessages.shell("podcasts.country"), selection: Binding(
                        get: { country ?? details.country },
                        set: { selected in Task { await chooseCountry(selected) } }
                    )) {
                        ForEach(details.countries, id: \.self) { code in
                            Text(locale.localizedString(forRegionCode: code.uppercased()) ?? code.uppercased())
                                .tag(code)
                        }
                    }
                    .disabled(savingCountry)
                }
                Spacer()
                let genres = details.genres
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
            .padding(.horizontal)
        }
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
                if !hasCards(in: page, section: "search") {
                    emptyNote("podcasts.noResults")
                }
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
            .padding(.horizontal)
    }

    private func retryRow(_ message: String) -> some View {
        VStack(spacing: 6) {
            Text(message).font(.footnote).foregroundStyle(.secondary)
            Button(StationMessages.shell("common.retry")) { Task { await reload() } }
                .disabled(loading)
        }
        .padding(.horizontal)
    }

    private func chooseCountry(_ selected: String) async {
        guard !savingCountry, let request,
              selected != (country ?? page?.podcasts?.country),
              case let .paired(station) = model.phase else { return }
        countryFailure = nil
        if model.canWriteLibrary {
            savingCountry = true
            defer { savingCountry = false }
            do {
                let result = try await model.client.sendCommand(
                    .setPodcastCountry, CommandRequest(ref: "station:podcasts", country: selected), using: station
                )
                guard !Task.isCancelled, request.owner == model.podcastDirectoryOwner else { return }
                guard result.status == .done || result.status == .unchanged else {
                    countryFailure = StationMessages.shell("common.loadFailed")
                    return
                }
            } catch {
                if !Task.isCancelled, request.owner == model.podcastDirectoryOwner {
                    countryFailure = error.localizedDescription
                }
                return
            }
            country = nil
            countryRevision = UUID()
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
        let load = UUID()
        pendingPage?.cancel()
        let client = model.client
        let pending = Task {
            if debounced { try await Task.sleep(for: .milliseconds(300)) }
            return try await client.podcastsPage(
                query: request.query, country: request.country,
                genre: request.query.isEmpty ? request.genre : nil, using: station
            )
        }
        activeLoad = load
        pendingPage = pending
        loading = true
        failedRequest = nil
        defer {
            if activeLoad == load {
                pendingPage = nil
                loading = false
            }
        }
        do {
            let response = try await withTaskCancellationHandler(
                operation: { try await pending.value },
                onCancel: { pending.cancel() }
            )
            guard !Task.isCancelled, !pending.isCancelled, activeLoad == load, request == self.request else { return }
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
            guard !Task.isCancelled, !pending.isCancelled, activeLoad == load, request == self.request else { return }
            failedRequest = request
        }
    }
}
