import Foundation
import SoundsibleContract
import SoundsibleCore

enum DeepLinkTarget: Equatable, Sendable {
    case entity(Ref, title: String?)
    case playlist(Ref, title: String?)
    case playTrack(id: String)
    case sharedTrack(TrackShareCapsule)
    case invite(baseURL: URL?, token: String)
    case pair(PairingPayload)
    case tab(AppTabID)
    case dj
}

enum DeepLinkRouter {
    static func parse(url: URL) -> DeepLinkTarget? {
        if let capsule = TrackSharePolicy.parse(url) {
            return .sharedTrack(capsule)
        }
        if let payload = PairingPayload.parse(url.absoluteString) {
            return .pair(payload)
        }
        if let invite = InviteLinkParser.parse(url.absoluteString) {
            return .invite(baseURL: invite.baseURL, token: invite.token)
        }

        guard url.scheme?.lowercased() == "soundsible" else { return nil }
        let host = url.host?.lowercased()
        let pathParts = url.pathComponents.filter { $0 != "/" }
        let segments: [String] = if let host, !host.isEmpty {
            [host] + pathParts
        } else {
            pathParts
        }
        guard let head = segments.first?.lowercased() else { return nil }
        let tail = segments.count > 1 ? segments.dropFirst().joined(separator: "/") : nil

        switch head {
        case "track":
            guard let tail, !tail.isEmpty else { return nil }
            return .playTrack(id: tail)
        case "album":
            guard let tail, !tail.isEmpty else { return nil }
            return .entity(tail.contains(":") ? tail : "album:\(tail)", title: nil)
        case "artist":
            guard let tail, !tail.isEmpty else { return nil }
            return .entity(tail.contains(":") ? tail : "artist:\(tail)", title: nil)
        case "playlist":
            guard let tail, !tail.isEmpty else { return nil }
            return .playlist(tail.contains(":") ? tail : "playlist:\(tail)", title: nil)
        case "podcast":
            guard let tail, !tail.isEmpty else { return nil }
            return .entity(tail.contains(":") ? tail : "podcast:\(tail)", title: nil)
        case "home":
            return .tab(.home)
        case "discover":
            // Discover is Search's idle state.
            return .tab(.search)
        case "library":
            return .tab(.library)
        case "podcasts":
            return .tab(.podcasts)
        case "dj":
            return .dj
        case "downloads":
            return .tab(.downloads)
        case "search":
            return .tab(.search)
        case "settings":
            return .tab(.settings)
        case "favourites", "playlists", "songs", "albums", "artists", "bookmarks", "live":
            return AppTabID(rawValue: head).map(DeepLinkTarget.tab)
        default:
            return nil
        }
    }

    static func parseSpotlightIdentifier(_ identifier: String) -> DeepLinkTarget? {
        if identifier.hasPrefix("spotlight:track:") {
            let id = String(identifier.dropFirst("spotlight:track:".count))
            return id.isEmpty ? nil : .playTrack(id: id)
        }
        if identifier.hasPrefix("spotlight:album:") {
            let ref = String(identifier.dropFirst("spotlight:album:".count))
            return ref.isEmpty ? nil : .entity(ref, title: nil)
        }
        if identifier.hasPrefix("spotlight:artist:") {
            let ref = String(identifier.dropFirst("spotlight:artist:".count))
            return ref.isEmpty ? nil : .entity(ref, title: nil)
        }
        if identifier.hasPrefix("spotlight:playlist:") {
            let ref = String(identifier.dropFirst("spotlight:playlist:".count))
            return ref.isEmpty ? nil : .playlist(ref, title: nil)
        }
        if identifier.hasPrefix("track:") {
            let id = String(identifier.dropFirst("track:".count))
            return id.isEmpty ? nil : .playTrack(id: id)
        }
        if identifier.hasPrefix("playlist:") {
            return .playlist(identifier, title: nil)
        }
        if identifier.hasPrefix("album:") || identifier.hasPrefix("artist:") || identifier.hasPrefix("podcast:") {
            return .entity(identifier, title: nil)
        }
        return nil
    }
}

/// Deep links waiting for the shell: invites and pairing payloads go to the
/// pairing screen, everything else to the paired shell once it can open them.
@MainActor
@Observable
final class DeepLinkInbox {
    var pendingDeepLink: DeepLinkTarget?
    var pendingInvite: InviteLinkParser.Parsed?
    var pendingPairPayload: PairingPayload?

    func handle(_ target: DeepLinkTarget) {
        switch target {
        case let .invite(baseURL, token):
            pendingInvite = InviteLinkParser.Parsed(baseURL: baseURL, token: token)
        case let .pair(payload):
            pendingPairPayload = payload
        default:
            pendingDeepLink = target
        }
    }
}
