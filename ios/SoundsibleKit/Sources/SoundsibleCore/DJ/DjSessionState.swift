import Foundation
import SoundsibleContract

public enum DjPhase: String, Codable, Equatable, Sendable {
    case idle
    case starting
    case ready
    case degraded
    case repairing
    case exhausted
}

public enum DjTransitionPhase: String, Codable, Equatable, Sendable {
    case idle
    case armed
    case mixing
}

public struct DjSourceEntry: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let label: String
    public var activation: Int
    public let tracks: [PlayableItem]

    public init(id: String = UUID().uuidString, label: String, activation: Int, tracks: [PlayableItem]) {
        self.id = id
        self.label = label
        self.activation = activation
        self.tracks = tracks
    }
}

public struct DjRouteEntry: Equatable, Identifiable, Sendable {
    public let queueID: String
    public let item: PlayableItem
    public var kind: DjRouteKind
    public var ownerQueueID: String?
    public var proposal: DjTransitionProposal?
    public var fromAnalysis: DjAnalysis?
    public var toAnalysis: DjAnalysis?
    public var sourceSetLabel: String?
    public var reason: String?

    public var id: String { queueID }

    public var policyRow: DjRouteRow {
        DjRouteRow(
            key: queueID,
            kind: kind.rawValue,
            owner: ownerQueueID,
            recording: item.trackID ?? item.id
        )
    }

    public init(
        queueID: String = UUID().uuidString,
        item: PlayableItem,
        kind: DjRouteKind,
        ownerQueueID: String? = nil,
        proposal: DjTransitionProposal? = nil,
        fromAnalysis: DjAnalysis? = nil,
        toAnalysis: DjAnalysis? = nil,
        sourceSetLabel: String? = nil,
        reason: String? = nil
    ) {
        self.queueID = queueID
        self.item = item
        self.kind = kind
        self.ownerQueueID = ownerQueueID
        self.proposal = proposal
        self.fromAnalysis = fromAnalysis
        self.toAnalysis = toAnalysis
        self.sourceSetLabel = sourceSetLabel
        self.reason = reason
    }
}

public struct DjSessionState: Equatable, Sendable {
    public var isActive: Bool = false
    public var phase: DjPhase = .idle
    public var mixing: Bool = true
    public var sources: [DjSourceEntry] = []
    public var heard: [PlayableItem] = []
    public var route: [DjRouteEntry] = []
    public var currentQueueID: String?
    public var nextActivation: Int = 1
    public var revision: Int = 0
    public var segmentIndex: Int = 0
    public var repairInFlight: Bool = false
    public var pendingDirection: Bool = false
    public var transitionPhase: DjTransitionPhase = .idle
    public var transitionTargetQueueID: String?
    public var transitionAtSec: Double?

    public init() {}

    public var currentIndex: Int {
        guard let currentQueueID,
              let idx = route.firstIndex(where: { $0.queueID == currentQueueID }) else {
            return route.isEmpty ? -1 : 0
        }
        return idx
    }

    public var remainingCount: Int {
        let cur = currentIndex
        guard cur >= 0 else { return 0 }
        return max(0, route.count - cur - 1)
    }

    public var needsRefill: Bool {
        isActive
            && phase != .starting
            && phase != .exhausted
            && !pendingDirection
            && !repairInFlight
            && remainingCount <= DjRoutePolicy.refillThreshold
    }

    public var protectedKeys: Set<String> {
        var keys: Set<String> = []
        if let currentQueueID { keys.insert(currentQueueID) }
        if transitionPhase != .idle, let transitionTargetQueueID {
            keys.insert(transitionTargetQueueID)
        }
        return keys
    }

    public var editableFromIndex: Int {
        let cur = max(0, currentIndex)
        let floor: Int = {
            guard transitionPhase != .idle,
                  let target = transitionTargetQueueID,
                  let targetIdx = route.firstIndex(where: { $0.queueID == target }) else {
                return cur
            }
            return max(cur, targetIdx)
        }()
        return DjRoutePolicy.editableFrom(rows: route.map(\.policyRow), current: cur, floor: floor)
    }

    public mutating func addSource(label: String, tracks: [PlayableItem]) -> DjSourceEntry {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = DjSourceEntry(
            label: trimmed.isEmpty ? "DJ Set" : trimmed,
            activation: nextActivation,
            tracks: tracks.filter(\.isPlayable)
        )
        nextActivation += 1
        if let existingIdx = sources.firstIndex(where: { $0.label.caseInsensitiveCompare(source.label) == .orderedSame }) {
            sources[existingIdx] = source
        } else {
            sources.append(source)
        }
        revision += 1
        return source
    }

    @discardableResult
    public mutating func removeSource(id: String) -> Bool {
        let before = sources.count
        sources.removeAll { $0.id == id }
        if sources.count != before {
            revision += 1
            return true
        }
        return false
    }

    public mutating func recordHeard(_ item: PlayableItem) {
        let key = item.trackID ?? item.id
        heard.removeAll { ($0.trackID ?? $0.id) == key }
        heard.append(item)
        if heard.count > 15 {
            heard.removeFirst(heard.count - 15)
        }
    }

    public func liveDictionary() -> [String: JSONValue] {
        var transition: [String: JSONValue] = [
            "status": .string(transitionPhase.rawValue),
        ]
        if transitionPhase != .idle {
            if let next = transitionTargetQueueID {
                transition["next_queue_id"] = .string(next)
            }
            if let at = transitionAtSec, at.isFinite {
                transition["at"] = .number(at)
            }
        }
        return [
            "phase": .string(phase.rawValue),
            "repairing": .bool(repairInFlight),
            "pending_direction": .bool(pendingDirection),
            "mixing": .bool(mixing),
            "transition": .object(transition),
        ]
    }

    public func exportWorkspace() -> [String: JSONValue] {
        let wireSources: [JSONValue] = sources.map { src in
            .object([
                "id": .string(src.id),
                "label": .string(src.label),
                "activation": .number(Double(src.activation)),
                "tracks": .array(src.tracks.map { .object(PlayQueue.wireTrack(for: $0)) }),
            ])
        }
        let wireHeard: [JSONValue] = heard.suffix(15).map { item in
            .object(["id": .string(item.trackID ?? item.id)])
        }
        return [
            "sources": .array(wireSources),
            "heard": .array(wireHeard),
            "plan": .object([:]),
            "staleSeams": .array([]),
        ]
    }

    public mutating func restoreWorkspace(
        _ workspace: [String: JSONValue]?,
        collection: SyncCollection?
    ) {
        guard let workspace else { return }
        if case let .array(rawSources)? = workspace["sources"] {
            var restoredSources: [DjSourceEntry] = []
            var maxActivation = 0
            for raw in rawSources {
                guard case let .object(obj) = raw,
                      case let .string(label)? = obj["label"] else { continue }
                let id: String = if case let .string(rawID)? = obj["id"], !rawID.isEmpty {
                    rawID
                } else {
                    UUID().uuidString
                }
                let activation: Int = if case let .number(num)? = obj["activation"], num.isFinite {
                    Int(num)
                } else {
                    maxActivation + 1
                }
                maxActivation = max(maxActivation, activation)
                var sourceTracks: [PlayableItem] = []
                if case let .array(rawTracks)? = obj["tracks"] {
                    for rawTrack in rawTracks {
                        if case let .object(trackObj) = rawTrack,
                           let track = PlayableItem.fromWireTrack(trackObj, collection: collection) {
                            sourceTracks.append(track)
                        }
                    }
                }
                restoredSources.append(
                    DjSourceEntry(id: id, label: label, activation: activation, tracks: sourceTracks)
                )
            }
            sources = restoredSources
            nextActivation = max(nextActivation, maxActivation + 1)
        }

        if case let .array(rawHeard)? = workspace["heard"] {
            var restoredHeard: [PlayableItem] = []
            for entry in rawHeard {
                if case let .object(obj) = entry {
                    if let full = PlayableItem.fromWireTrack(obj, collection: collection) {
                        restoredHeard.append(full)
                    } else if case let .string(id)? = obj["id"],
                              let synced = collection?.song(sourceID: id),
                              let playable = collection?.playable(synced) {
                        restoredHeard.append(playable)
                    }
                } else if case let .string(id) = entry,
                          let synced = collection?.song(sourceID: id),
                          let playable = collection?.playable(synced) {
                    restoredHeard.append(playable)
                }
            }
            heard = Array(restoredHeard.suffix(15))
        }
    }
}
