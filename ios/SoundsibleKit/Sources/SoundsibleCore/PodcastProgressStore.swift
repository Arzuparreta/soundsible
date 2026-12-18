import Foundation

/// Local progress for one verified station account. A Page has the enclosure
/// and feed, while Sync files can join it through the feed/subscription and GUID.
public struct PodcastProgressStore {
    private struct Record: Codable {
        var keys: Set<String>
        var position: Double
        var completed: Bool
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    static func episodeKeys(enclosure: String?, feed: String?, subscription: String?, guid: String?) -> [[String]] {
        var keys: [[String]] = []
        if let enclosure, !enclosure.isEmpty { keys.append(["enclosure", enclosure]) }
        if let guid, !guid.isEmpty {
            if let feed, !feed.isEmpty { keys.append(["feed", feed, guid]) }
            if let subscription, !subscription.isEmpty { keys.append(["subscription", subscription, guid]) }
        }
        return keys
    }

    private func key(_ parts: [String]) -> String {
        // Length prefixes distinguish every tuple without restricting episode GUIDs.
        parts.map { "\($0.utf8.count):\($0)" }.joined()
    }

    private func keys(for item: PlayableItem) -> Set<String> {
        guard item.kind == "podcast_episode" else { return [] }
        var keys = item.podcastProgressKeys ?? []
        if let itemID = item.itemID { keys.append(["item", itemID]) }
        if let trackID = item.trackID { keys.append(["file", trackID]) }
        keys.append(["ref", item.id])
        return Set(keys.map(key))
    }

    private func storageKey(owner: String) -> String { "com.soundsible.player.podcasts." + owner }

    private func records(owner: String) -> [Record] {
        guard let data = defaults.data(forKey: storageKey(owner: owner)),
              let records = try? JSONDecoder().decode([Record].self, from: data)
        else { return [] }
        return records
    }

    public func position(for item: PlayableItem, owner: String) -> Double {
        let keys = keys(for: item)
        guard !keys.isEmpty else { return 0 }
        let records = records(owner: owner)
        guard let record = records.first(where: { !$0.keys.isDisjoint(with: keys) }) else { return 0 }
        return PodcastPolicy.resumePosition(record.position, completed: record.completed)
    }

    public func save(_ item: PlayableItem, owner: String, position: Double, duration: Double, completed: Bool) {
        var keys = keys(for: item)
        guard !keys.isEmpty, let position = PodcastPolicy.progressPosition(position, duration: duration) else { return }
        let existing = records(owner: owner)
        var remaining: [Record] = []
        for record in existing {
            if record.keys.isDisjoint(with: keys) {
                remaining.append(record)
            } else {
                keys.formUnion(record.keys)
            }
        }
        let record = Record(
            keys: keys, position: position,
            completed: PodcastPolicy.progressCompleted(position, duration: duration, completed: completed)
        )
        let records = [record] + remaining.prefix(PodcastPolicy.maxRecords - 1)
        if let encoded = try? JSONEncoder().encode(records) {
            defaults.set(encoded, forKey: storageKey(owner: owner))
        }
    }
}
