import Foundation

enum SearchHistoryStorage {
    static func historyKey(owner: String) -> String {
        "music-search-history.\(owner)"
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
        "music-search-supported.\(owner)"
    }
}
