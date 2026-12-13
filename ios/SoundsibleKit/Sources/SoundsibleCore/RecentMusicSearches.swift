public struct RecentMusicSearches: Codable, Equatable, Sendable {
    public private(set) var queries: [String] = []
    public private(set) var enabled = SearchHistoryPolicy.enabledByDefault

    public init() {}

    public mutating func commit(_ input: String) {
        guard enabled, let query = SearchHistoryPolicy.committedQuery(input),
              !query.lowercased().hasPrefix("yt:"), YouTubeInput.videoID(query) == nil
        else { return }
        queries = SearchHistoryPolicy.remember(query, in: queries)
    }

    public mutating func remove(_ query: String) {
        queries.removeAll { $0.utf16.elementsEqual(query.utf16) }
    }

    public mutating func clear() {
        queries.removeAll()
    }

    public mutating func setEnabled(_ enabled: Bool) {
        self.enabled = enabled
        if !enabled { clear() }
    }
}
