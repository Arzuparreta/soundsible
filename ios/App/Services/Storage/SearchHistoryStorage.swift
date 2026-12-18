import Foundation
import SoundsibleCore
import SwiftUI

enum SearchHistoryStorage {
    static func decode(_ data: Data) -> RecentMusicSearches {
        (try? JSONDecoder().decode(RecentMusicSearches.self, from: data)) ?? RecentMusicSearches()
    }

    @MainActor
    static func mutate(_ data: Binding<Data>, _ change: (inout RecentMusicSearches) -> Void) {
        let before = decode(data.wrappedValue)
        var history = before
        change(&history)
        guard history != before, let encoded = try? JSONEncoder().encode(history) else { return }
        data.wrappedValue = encoded
    }

    static func historyKey(owner: String) -> String {
        PreferenceKeys.searchHistory(owner: owner)
    }

    static func supportsSearch(owner: String) -> Bool {
        UserDefaults.standard.bool(forKey: capabilityKey(owner: owner))
    }

    static func setSupportsSearch(_ supported: Bool, owner: String) {
        UserDefaults.standard.set(supported, forKey: capabilityKey(owner: owner))
    }

    static func remove(owner: String) {
        UserDefaults.standard.removeObject(forKey: historyKey(owner: owner))
        UserDefaults.standard.removeObject(forKey: capabilityKey(owner: owner))
    }

    private static func capabilityKey(owner: String) -> String {
        PreferenceKeys.searchSupported(owner: owner)
    }
}
