import Foundation
import SoundsibleContract

public struct DjRouteRow: Equatable, Sendable {
    public let key: String
    public let kind: String
    public let owner: String?
    public let group: String?
    public let recording: String

    public var bridgeOwner: String? {
        kind == "bridge" ? owner : nil
    }

    public init(
        key: String,
        kind: String,
        owner: String? = nil,
        group: String? = nil,
        recording: String? = nil
    ) {
        self.key = key
        self.kind = kind
        self.owner = owner
        self.group = group
        self.recording = recording ?? key
    }
}

/// Shared DJ route rules matching `shared/contracts/dj_route_rules.json`.
public enum DjRoutePolicy {
    public static let refillThreshold = 3

    public static func editableFrom(rows: [DjRouteRow], current: Int, floor: Int) -> Int {
        editableFrom(rows: rows, current: current, floor: floor, key: \.key, owner: \.bridgeOwner)
    }

    public static func editableFrom<T>(
        rows: [T],
        current: Int,
        floor: Int,
        key: (T) -> String,
        owner: (T) -> String?
    ) -> Int {
        let protectedEnd = max(current, floor)
        let start = protectedEnd + 1
        let upper = min(start, rows.count)
        let lower = max(0, current)
        let owners = Set(rows[lower..<upper].compactMap(owner))
        if owners.isEmpty { return start }
        let last = (start..<rows.count).last {
            owners.contains(key(rows[$0])) || (owner(rows[$0]).map { owners.contains($0) } ?? false)
        }
        return last.map { $0 + 1 } ?? start
    }

    public static func block(rows: [DjRouteRow], target: String) -> [String]? {
        guard let row = rows.first(where: { $0.key == target }) else { return nil }
        let parent = row.bridgeOwner ?? target
        return rows.filter { $0.key == parent || $0.bridgeOwner == parent }.map(\.key)
    }

    public static func moveBefore(
        rows: [DjRouteRow],
        target: String,
        before: String?,
        floor: Int
    ) -> [String]? {
        guard let row = rows.first(where: { $0.key == target }),
              let blockKeys = block(rows: rows, target: target) else { return nil }
        let parent = row.bridgeOwner ?? target
        let moving = Set(blockKeys)
        if !moving.contains(parent) { return nil }
        if let before, moving.contains(before) { return nil }
        guard let start = rows.firstIndex(where: { moving.contains($0.key) }),
              start > floor else { return nil }
        let rest = rows.filter { !moving.contains($0.key) }
        let anchor = before.flatMap { block(rows: rows, target: $0)?.first }
        let found = before == nil ? rest.count : (rest.firstIndex { $0.key == anchor } ?? rest.count)
        let at = max(floor + 1, found)
        let movedOrdered = rows.filter { moving.contains($0.key) }.map(\.key)
        return rest.prefix(at).map(\.key) + movedOrdered + rest.dropFirst(at).map(\.key)
    }

    public static func moveToIndex(
        rows: [DjRouteRow],
        target: String,
        destination: Int,
        floor: Int
    ) -> [String]? {
        guard rows.indices.contains(destination),
              let blockKeys = block(rows: rows, target: target) else { return nil }
        let moving = Set(blockKeys)
        if moving.contains(rows[destination].key) { return nil }
        guard let neighbour = block(rows: rows, target: rows[destination].key),
              let firstNeighbour = neighbour.first,
              let lastNeighbour = neighbour.last,
              let sourceStart = rows.firstIndex(where: { moving.contains($0.key) }) else {
            return nil
        }
        let upward = destination < sourceStart
        if upward {
            return moveBefore(rows: rows, target: target, before: firstNeighbour, floor: floor)
        }
        let rest = rows.filter { !moving.contains($0.key) }
        let afterIdx = (rest.firstIndex { $0.key == lastNeighbour } ?? -1) + 1
        let beforeKey = rest.indices.contains(afterIdx) ? rest[afterIdx].key : nil
        return moveBefore(rows: rows, target: target, before: beforeKey, floor: floor)
    }

    public static func requestInsertion(rows: [DjRouteRow], floor: Int, before: String?) -> Int {
        if let before,
           let anchor = block(rows: rows, target: before)?.first,
           let idx = rows.firstIndex(where: { $0.key == anchor }),
           idx > floor {
            return idx
        }
        return min(rows.count, floor + 1)
    }

    public static func removed(rows: [DjRouteRow], target: String) -> [String] {
        guard rows.contains(where: { $0.key == target }) else { return [] }
        return rows.filter { $0.key == target || $0.bridgeOwner == target }.map(\.key)
    }

    public static func repairHorizon(future: [DjRouteRow], limit: Int) -> Int {
        let count = min(limit, future.count)
        for index in 0..<count {
            guard let owner = future[index].bridgeOwner else { continue }
            let ownerIdx = future.firstIndex(where: { $0.key == owner })
            if ownerIdx == nil || ownerIdx! >= count {
                return index
            }
        }
        return count
    }

    public static func sessionSurvivors(future: [DjRouteRow], lead: String?) -> [String] {
        let wanted = Set(future.filter {
            $0.kind == "user" && $0.group == nil && (lead == nil || $0.recording != lead)
        }.map(\.key))
        return future.filter { wanted.contains($0.key) || ($0.bridgeOwner.map { wanted.contains($0) } ?? false) }.map(\.key)
    }

    public static func replan(previous: [DjRouteRow], generated: [DjRouteRow]) -> [String]? {
        let requests = Set(previous.filter { $0.kind == "user" }.map(\.key))
        let kept = previous.enumerated().filter { (_, row) in
            row.kind == "user" || (row.bridgeOwner.map { requests.contains($0) } ?? false)
        }
        let keptRecordings = Set(kept.map { $0.element.recording })
        let filler = generated.filter { !keptRecordings.contains($0.recording) }
        let size = kept.count + filler.count
        if let lastKept = kept.last?.offset, lastKept >= size {
            return nil
        }
        let anchors = Dictionary(uniqueKeysWithValues: kept.map { ($0.offset, $0.element.key) })
        var next = 0
        return (0..<size).map { index in
            if let anchor = anchors[index] { return anchor }
            defer { next += 1 }
            return filler[next].key
        }
    }
}
