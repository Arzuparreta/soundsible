import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

/// The Podcasts tab. The shell builds it without arguments; the model is made
/// from the app model once and kept for the life of the screen.
struct PodcastsTabScreen: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        ScreenHost(make: { PodcastsModel(app: app) }) { PodcastsScreen(model: $0) }
    }
}

struct PodcastsScreen: View {
    @State private var model: PodcastsModel
    @State private var interactions = PageInteractionController()
    private let design = DesignAppearance()

    init(model: PodcastsModel) {
        _model = State(initialValue: model)
    }

    var body: some View {
        StationPageScrollView {
            filters

            if let countryFailure = model.countryFailure {
                NoticeBanner(tone: .warning, message: countryFailure)
                    .padding(.horizontal, design.density.gutter)
            }

            if let currentPage = model.currentPage {
                PageRenderer(page: currentPage, interactions: interactions, onAfterCommand: {
                    await model.reload()
                })
                if !model.failed { status(for: currentPage) }
                if model.searchUnavailableWithoutResults, let followed = model.followed {
                    PageRenderer(page: followed, interactions: interactions)
                }
            } else if let followed = model.followed {
                PageRenderer(page: followed, interactions: interactions)
            }

            if model.loading {
                PageSkeletonPlaceholder(layouts: [.rail(count: 4)])
            } else if model.failed {
                RetryNoticeBanner(message: StationMessages.shell("common.loadFailed")) {
                    Task { await model.reload() }
                }
            }
        }
        .navigationTitle(StationMessages.main("nav.podcasts"))
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink(
                    value: Route.collection(
                        .stationPodcasts,
                        title: StationMessages.main("podcastShow.downloadedOnStation")
                    )
                ) {
                    IconView(.download)
                }
                .accessibilityLabel(StationMessages.main("podcastShow.downloadedOnStation"))
            }
        }
        .searchable(text: $model.query, prompt: Text(StationMessages.main("podcasts.searchPlaceholder")))
        .onChange(of: model.countryRevision) { model.genre = nil }
        .task(id: model.request) {
            await model.loadIfNeeded()
        }
        .refreshable { await model.reload() }
        .pageInteractions(interactions)
    }

    @ViewBuilder
    private var filters: some View {
        if let details = model.page?.podcasts {
            PodcastFilters(
                details: details,
                genres: model.genres,
                showsGenres: !model.isSearching,
                country: Binding(
                    get: { model.selectedCountry(from: details.country) },
                    set: { selected in Task { await model.chooseCountry(selected) } }
                ),
                genre: $model.genre,
                countryDisabled: model.isSavingCountry
            )
        }
    }

    @ViewBuilder
    private func status(for page: Page) -> some View {
        ForEach(Array(model.status(for: page).enumerated()), id: \.offset) { _, item in
            switch item {
            case let .retry(message):
                RetryNoticeBanner(message: message) {
                    Task { await model.reload() }
                }
            case let .note(message):
                EmptyState(icon: model.isSearching || model.genre != nil ? .search : .source, title: message)
            }
        }
    }
}

/// The country and category menus above the directory.
struct PodcastFilters: View {
    let details: PodcastsDetails
    let genres: [PodcastGenre]
    let showsGenres: Bool
    @Binding var country: String
    @Binding var genre: String?
    var countryDisabled = false
    private let design = DesignAppearance()

    var body: some View {
        HStack {
            if !details.countries.isEmpty {
                PodcastCountryPicker(countries: details.countries, country: $country)
                    .disabled(countryDisabled)
            }
            Spacer()
            if showsGenres, !genres.isEmpty || genre != nil {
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
        .font(design.font(.label, weight: .medium))
        .tint(design.resolvedAccentInk.swiftUIColor)
        .padding(.horizontal, design.density.gutter)
    }
}
