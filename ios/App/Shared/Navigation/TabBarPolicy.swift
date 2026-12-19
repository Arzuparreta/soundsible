import Foundation

/// Which destinations the tab bar shows: the web's rules
/// (`ui_web/src/lib/bottomNavigation.ts`) applied to the app's destinations.
/// Three to five distinct destinations; anything else falls back to the
/// defaults. The bar must keep Library or Settings, because destinations that
/// are not in the bar stay reachable from those two.
enum TabBarPolicy {
    static let minimum = 3
    static let maximum = 5
    static let defaults: [AppTabID] = [.home, .favourites, .search, .settings]

    /// What an older build stored, mapped to today's destinations.
    private static let legacy: [String: AppTabID] = ["discover": .search]

    /// The stored choice, or the defaults when it is not a valid bar.
    static func resolve(stored: [String]?) -> [AppTabID] {
        guard let stored else { return defaults }
        var tabs: [AppTabID] = []
        for raw in stored {
            guard let tab = AppTabID(rawValue: raw) ?? legacy[raw] else { continue }
            if !tabs.contains(tab) { tabs.append(tab) }
        }
        return isValid(tabs) ? tabs : defaults
    }

    static func isValid(_ tabs: [AppTabID]) -> Bool {
        (minimum...maximum).contains(tabs.count)
            && Set(tabs).count == tabs.count
            && (tabs.contains(.library) || tabs.contains(.settings))
    }

    /// The bar to draw: the choice limited to what the station offers, topped
    /// up from the defaults and then from the other destinations when that
    /// leaves fewer than the minimum.
    static func bar(preferred: [AppTabID], available: [AppTabID]) -> [AppTabID] {
        var tabs = preferred.filter(available.contains)
        for tab in defaults + available where tabs.count < minimum && available.contains(tab) && !tabs.contains(tab) {
            tabs.append(tab)
        }
        return Array(tabs.prefix(maximum))
    }

    static func canAdd(to tabs: [AppTabID]) -> Bool {
        tabs.count < maximum
    }

    static func canRemove(_ tab: AppTabID, from tabs: [AppTabID]) -> Bool {
        guard tabs.contains(tab), tabs.count > minimum else { return false }
        return isValid(tabs.filter { $0 != tab })
    }
}
