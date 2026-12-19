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
            ScreenHost(make: { HomeModel(app: model) }) { HomeScreen(model: $0) }
        case .library:
            ScreenHost(make: { LibraryModel(section: nil, title: model.session.pairedConnection?.label ?? "", app: model) }) {
                LibraryScreen(model: $0)
            }
        case .search:
            ScreenHost(make: { SearchModel(app: model) }) { SearchScreen(model: $0) }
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
                ScreenHost(make: { LibraryModel(section: section, title: tab.title, app: model) }) { LibraryScreen(model: $0) }
            }
        }
    }
}
