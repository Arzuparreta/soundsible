import SoundsibleCore
import SwiftUI

/// The root screen of a tab-bar destination. The tab bar, the sidebar and
/// `Route.destination` all build it here, so a destination looks the same
/// wherever it is opened from.
struct TabDestinationView: View {
    let tab: AppTabID

    @Environment(AppModel.self) private var model

    var body: some View {
        switch tab {
        case .home:
            HomeScreen(model: HomeModel(app: model))
        case .library:
            LibraryScreen(model: LibraryModel(section: nil, title: model.session.pairedConnection?.label ?? "", app: model))
        case .search:
            SearchScreen(model: SearchModel(app: model))
        case .podcasts:
            PodcastsTabScreen()
                .id(model.session.podcastDirectoryScope)
        case .downloads:
            DownloadsSettingsView()
                .id(model.session.pairingGeneration)
        case .settings:
            SettingsView()
        case .live, .playlists, .favourites, .songs, .albums, .artists, .bookmarks:
            if let section = tab.collectionSection {
                LibraryScreen(model: LibraryModel(section: section, title: tab.title, app: model))
            }
        }
    }
}
