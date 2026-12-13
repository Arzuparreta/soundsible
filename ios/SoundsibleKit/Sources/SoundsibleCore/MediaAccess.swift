import Foundation
import SoundsibleContract

/// Resolves only station-relative Media paths. Never adds a key to another origin.
public struct MediaAccess: Sendable {
    private let baseURL: URL
    private let key: String

    init(baseURL: URL, key: String) {
        self.baseURL = baseURL
        self.key = key
    }

    public static let prefix = "/api/v1/media/"

    public func url(for path: MediaPath) -> URL? {
        guard let url = Self.stationURL(for: path, baseURL: baseURL),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: true)
        else { return nil }
        parts.queryItems = [URLQueryItem(name: "key", value: key)]
        return parts.url
    }

    public static func stationURL(for path: MediaPath, baseURL: URL) -> URL? {
        stationURL(for: path, baseURL: baseURL, artwork: false)
    }

    public static func stationArtworkURL(for path: MediaPath, baseURL: URL) -> URL? {
        stationURL(for: path, baseURL: baseURL, artwork: true)
    }

    private static func stationURL(for path: MediaPath, baseURL: URL, artwork: Bool) -> URL? {
        guard path.hasPrefix(Self.prefix),
              let parts = URLComponents(string: path),
              parts.scheme == nil, parts.host == nil,
              parts.fragment == nil,
              parts.path.hasPrefix(Self.prefix),
              !parts.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
        else { return nil }
        if let query = parts.queryItems {
            guard artwork, parts.path.hasSuffix("/artwork"), query.count == 1,
                  query[0].name == "revision", query[0].value?.isEmpty == false else { return nil }
        }
        return parts.url(relativeTo: baseURL)?.absoluteURL
    }
}
