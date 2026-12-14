import Foundation
import SoundsibleContract

/// Resolves only station-relative Media paths. Never adds a key to another origin.
public struct MediaAccess: Sendable {
    public enum RefKind: Equatable, Hashable, Sendable {
        case item
        case file
        case catalogTrack
        case artist
        case catalogArtist
        case album
        case catalogAlbum
        case playlist
        case podcast
        case episode
        case unknown(String)
    }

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

    public static func ref(from mediaPath: String?) -> Ref? {
        guard let mediaPath, mediaPath.hasPrefix(prefix),
              let parts = URLComponents(string: mediaPath),
              parts.scheme == nil, parts.host == nil, parts.fragment == nil,
              parts.path.hasPrefix(prefix)
        else { return nil }
        var raw = String(parts.path.dropFirst(prefix.count))
        if raw.hasSuffix("/artwork") {
            raw.removeLast("/artwork".count)
        }
        guard !raw.isEmpty,
              !raw.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
        else { return nil }
        return raw
    }

    public static func refKind(of ref: Ref) -> RefKind {
        let prefix = ref.split(separator: ":", maxSplits: 1).first.map(String.init) ?? ""
        return switch prefix {
        case "item": .item
        case "file": .file
        case "catalog_track": .catalogTrack
        case "artist": .artist
        case "catalog_artist": .catalogArtist
        case "album": .album
        case "catalog_album": .catalogAlbum
        case "playlist": .playlist
        case "podcast": .podcast
        case "episode": .episode
        default: .unknown(prefix)
        }
    }

    public static func isSameOrigin(_ url: URL, as baseURL: URL) -> Bool {
        guard let schemeA = url.scheme?.lowercased(), let schemeB = baseURL.scheme?.lowercased(),
              schemeA == schemeB,
              let hostA = url.host?.lowercased(), let hostB = baseURL.host?.lowercased(),
              hostA == hostB else {
            return false
        }
        let portA = url.port ?? defaultPort(for: schemeA)
        let portB = baseURL.port ?? defaultPort(for: schemeB)
        return portA == portB
    }

    private static func defaultPort(for scheme: String) -> Int? {
        switch scheme {
        case "http": 80
        case "https": 443
        default: nil
        }
    }

    public static func stationURL(for path: MediaPath, baseURL: URL) -> URL? {
        stationURL(for: path, baseURL: baseURL, artwork: false, size: nil)
    }

    public static func stationArtworkURL(for path: MediaPath, size: Int? = nil, baseURL: URL) -> URL? {
        stationURL(for: path, baseURL: baseURL, artwork: true, size: size)
    }

    private static func stationURL(path: MediaPath, baseURL: URL, artwork: Bool, size: Int?) -> URL? {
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
        guard let resolved = parts.url(relativeTo: baseURL)?.absoluteURL else { return nil }
        guard let size, size > 0, artwork,
              var updated = URLComponents(url: resolved, resolvingAgainstBaseURL: true)
        else { return resolved }
        var items = updated.queryItems ?? []
        items.append(URLQueryItem(name: "size", value: String(size)))
        updated.queryItems = items
        return updated.url ?? resolved
    }

    // Overload matching existing static label.
    private static func stationURL(for path: MediaPath, baseURL: URL, artwork: Bool, size: Int?) -> URL? {
        stationURL(path: path, baseURL: baseURL, artwork: artwork, size: size)
    }
}
