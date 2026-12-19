import SoundsibleContract
import SoundsibleCore
import SwiftUI

/// The screen a route opens, built with the stores its feature reads.
struct RouteDestination: View {
    let route: Route

    @Environment(AppModel.self) private var app

    var body: some View {
        switch route {
        case let .album(ref, title), let .artist(ref, title), let .podcastShow(ref, title), let .entity(ref, title):
            EntityPageScreen(ref: ref, fallbackTitle: title)
        case let .playlist(ref, title):
            ScreenHost(make: { LibraryModel(section: CollectionSection(rawValue: ref), title: title, app: app) }) {
                LibraryScreen(model: $0)
            }
        case let .collection(section, title):
            ScreenHost(make: { LibraryModel(section: section, title: title, app: app) }) { LibraryScreen(model: $0) }
        case .djWorkspace:
            DjWorkspaceView()
        case .settings:
            SettingsView()
        case let .destination(tab):
            TabDestinationView(tab: tab)
        }
    }
}

extension View {
    func withAppNavigationDestinations() -> some View {
        navigationDestination(for: Route.self) { route in
            RouteDestination(route: route)
        }
    }
}
