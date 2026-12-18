import Foundation
import SoundsibleContract
import SoundsibleCore

enum AppTabID: String, CaseIterable, Codable, Identifiable, Sendable {
    case home
    case discover
    case library
    case podcasts
    case dj
    case downloads
    case search
    case settings

    var id: String { rawValue }

    static let defaultPrimaryTabs: [AppTabID] = [.home, .discover, .library, .search]
}

extension AppTabID {
    var title: String {
        switch self {
        case .home: StationMessages.shell("nav.home")
        case .discover: StationMessages.native("nav.discover")
        case .library: StationMessages.shell("nav.library")
        case .podcasts: StationMessages.main("nav.podcasts")
        case .dj: StationMessages.native("nav.dj")
        case .downloads: StationMessages.native("nav.downloads")
        case .search: StationMessages.native("nav.search")
        case .settings: StationMessages.shell("nav.settings")
        }
    }

    var systemImage: String {
        switch self {
        case .home: "house"
        case .discover: "sparkles"
        case .library: "music.note.list"
        case .podcasts: "mic"
        case .dj: "wand.and.stars"
        case .downloads: "arrow.down.circle"
        case .search: "magnifyingglass"
        case .settings: "gearshape"
        }
    }

    @MainActor
    func isAvailable(in session: StationSessionStore) -> Bool {
        switch self {
        case .home, .library, .settings: true
        case .discover: session.capabilities.contains(.discoveryPages)
        case .podcasts: session.podcastDirectoryScope != nil
        case .dj: session.canUseDj
        case .downloads: session.capabilities.contains(.downloadQueue)
        case .search: session.searchHistoryOwner != nil
        }
    }
}

