import Foundation

enum InviteLinkParser {
    struct Parsed: Equatable {
        let baseURL: URL?
        let token: String
    }

    static func parse(_ raw: String) -> Parsed? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }

        var token: String?
        var baseURL: URL?
        if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            var root = URLComponents()
            root.scheme = components.scheme
            root.host = components.host
            root.port = components.port
            baseURL = root.url
        } else if let stationParam = components.queryItems?.first(where: { $0.name == "station" || $0.name == "url" })?.value {
            baseURL = PairingModel.normalizeServerURL(stationParam)
        }

        if let queryToken = components.queryItems?.first(where: { $0.name == "invite" || $0.name == "token" })?.value,
           !queryToken.isEmpty {
            token = queryToken
        } else {
            let parts = url.pathComponents.filter { $0 != "/" }
            if let idx = parts.firstIndex(of: "invite"), idx + 1 < parts.count {
                token = parts[idx + 1]
            } else if url.scheme?.lowercased() == "soundsible", url.host?.lowercased() == "invite", let first = parts.first {
                token = first
            }
        }

        guard let token, !token.isEmpty else { return nil }
        return Parsed(baseURL: baseURL, token: token)
    }
}
