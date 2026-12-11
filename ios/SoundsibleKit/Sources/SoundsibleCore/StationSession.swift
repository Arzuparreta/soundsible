import SoundsibleContract

public enum StationSession: Equatable, Sendable {
    case compatible(SessionResponse)
    case updateApp
    case updateEngine

    public var requiresUpdate: Bool {
        switch self {
        case .compatible: false
        case .updateApp, .updateEngine: true
        }
    }

    /// Capability is the intersection of what the station offers and the client implements.
    public func capabilities(implemented: Set<Capability>) -> Set<Capability> {
        guard case let .compatible(session) = self else { return [] }
        return implemented.intersection(session.capabilities)
    }
}
