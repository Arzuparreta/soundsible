import Foundation

public struct RecentMusicSearches: Codable, Equatable, Sendable {
    public private(set) var queries: [String] = []
    public private(set) var enabled = SearchHistoryPolicy.enabledByDefault

    public init() {}

    public mutating func commit(_ input: String) {
        guard enabled, let query = SearchHistoryPolicy.committedQuery(input),
              !query.lowercased().hasPrefix("yt:"), !Self.isYouTubeVideoLink(query)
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

    // Web routes recognized video links to YouTube even from the default music search.
    private static func isYouTubeVideoLink(_ query: String) -> Bool {
        guard let url = URLComponents(string: query),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let hostname = url.host?.lowercased(),
              (url.user ?? "").isEmpty, (url.password ?? "").isEmpty
        else { return false }

        let host = hostname.hasPrefix("www.") ? String(hostname.dropFirst(4)) : hostname
        let path = url.percentEncodedPath
        if host == "youtu.be" {
            return path.wholeMatch(of: #/\/([A-Za-z0-9_-]{11})\/?/#) != nil
        }
        guard ["youtube.com", "music.youtube.com", "m.youtube.com"].contains(host) else { return false }
        if path == "/watch",
           let value = url.queryItems?.first(where: { $0.name == "v" })?.value {
            let videoID = value.trimmingCharacters(in: SearchHistoryPolicy.whitespace)
            return videoID.wholeMatch(of: #/[A-Za-z0-9_-]{11}/#) != nil
        }
        return path.wholeMatch(of: #/\/(shorts|embed|live)\/([A-Za-z0-9_-]{11})\/?/#) != nil
    }
}
