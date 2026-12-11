import Foundation

public enum RepeatMode: String, Codable, Sendable, CaseIterable {
    case off, all, one
}

public enum QueueLane: String, Codable, Sendable {
    case manual, context, generated
}

/// A request can name the same recording twice. Editing and deck transitions
/// address the occurrence so each request keeps its own place in the program.
public struct QueueOccurrence: Equatable, Identifiable, Sendable {
    public let id = UUID()
    public let item: CarItem
    public let lane: QueueLane
}

public struct PlayQueue: Equatable, Sendable {
    public private(set) var entries: [QueueOccurrence]
    public private(set) var currentIndex: Int?
    public var repeatMode: RepeatMode
    public private(set) var isShuffled = false

    /// A shuffled walk through occurrence IDs keeps edits independent of the order displayed.
    private var shuffleOrder: [UUID] = []

    public init(items: [CarItem] = [], startIndex: Int? = nil, repeatMode: RepeatMode = .off) {
        entries = Self.occurrences(items, in: .context)
        currentIndex = if let startIndex, entries.indices.contains(startIndex) {
            startIndex
        } else {
            entries.isEmpty ? nil : 0
        }
        self.repeatMode = repeatMode
    }

    /// Select a new context while keeping the user's pending requests.
    public mutating func replaceContext(with items: [CarItem], startingAt index: Int) {
        let requests = upcoming.filter { $0.lane == .manual }
        self = PlayQueue(items: items, startIndex: index, repeatMode: repeatMode)
        if let currentIndex {
            entries.insert(contentsOf: requests, at: currentIndex + 1)
        }
    }

    public var items: [CarItem] { entries.map(\.item) }
    public var isEmpty: Bool { entries.isEmpty }
    public var count: Int { entries.count }
    public var current: CarItem? { currentOccurrence?.item }
    public var upNext: CarItem? { nextOccurrence?.item }

    public var currentOccurrence: QueueOccurrence? {
        currentIndex.map { entries[$0] }
    }

    public var nextOccurrence: QueueOccurrence? {
        indexAfterCurrent().map { entries[$0] }
    }

    public var upcoming: [QueueOccurrence] {
        guard let current = currentOccurrence, let currentIndex else { return [] }
        if !isShuffled { return Array(entries[(currentIndex + 1)...]) }
        guard let position = shuffleOrder.firstIndex(of: current.id) else { return [] }
        let ids = shuffleOrder[(position + 1)...]
        let byID = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
        return ids.compactMap { byID[$0] }
    }

    @discardableResult
    public mutating func advanceAfterPlaybackEnded() -> CarItem? {
        if repeatMode == .one { return current }
        return skipForward()
    }

    @discardableResult
    public mutating func skipForward() -> CarItem? {
        guard let next = indexAfterCurrent() else { return nil }
        currentIndex = next
        return current
    }

    @discardableResult
    public mutating func skipBackward(positionSec: Double = 0) -> CarItem? {
        guard positionSec <= 3, let currentIndex else { return current }
        if isShuffled, let occurrence = currentOccurrence,
           let position = shuffleOrder.firstIndex(of: occurrence.id) {
            if position > 0 {
                self.currentIndex = index(of: shuffleOrder[position - 1])
            } else if repeatMode == .all, let last = shuffleOrder.last {
                self.currentIndex = index(of: last)
            }
        } else if currentIndex > 0 {
            self.currentIndex = currentIndex - 1
        } else if repeatMode == .all {
            self.currentIndex = entries.indices.last
        }
        return current
    }

    public mutating func jump(to index: Int) {
        guard entries.indices.contains(index) else { return }
        currentIndex = index
    }

    public mutating func append(contentsOf newItems: [CarItem]) {
        let added = Self.occurrences(newItems, in: .context)
        entries.append(contentsOf: added)
        if currentIndex == nil, !entries.isEmpty { currentIndex = 0 }
        if isShuffled { shuffleOrder.append(contentsOf: added.map(\.id).shuffled()) }
    }

    public mutating func playNext(_ newItems: [CarItem]) {
        insertRequests(newItems, afterQueuedRequests: false)
    }

    public mutating func addRequests(_ newItems: [CarItem]) {
        insertRequests(newItems, afterQueuedRequests: true)
    }

    private mutating func insertRequests(_ newItems: [CarItem], afterQueuedRequests: Bool) {
        let added = Self.occurrences(newItems, in: .manual)
        guard !added.isEmpty else { return }
        guard let current = currentOccurrence else {
            entries = added
            self.currentIndex = 0
            if isShuffled { shuffleOrder = added.map(\.id) }
            return
        }
        let requests = afterQueuedRequests ? upcoming.prefix { $0.lane == .manual } : []
        let anchor = requests.last?.id ?? current.id
        guard let position = index(of: anchor) else { return }
        entries.insert(contentsOf: added, at: position + 1)
        currentIndex = index(of: current.id)
        if isShuffled, let position = shuffleOrder.firstIndex(of: anchor) {
            shuffleOrder.insert(contentsOf: added.map(\.id), at: position + 1)
        }
    }

    /// Keep the current occurrence and any listener requests or chosen context.
    public mutating func replaceGenerated(with newItems: [CarItem]) {
        let discarded = Set(upcoming.lazy.filter { $0.lane == .generated }.map(\.id))
        let currentID = currentOccurrence?.id
        entries.removeAll { discarded.contains($0.id) }
        shuffleOrder.removeAll { discarded.contains($0) }
        currentIndex = currentID.flatMap { index(of: $0) }
        appendGenerated(newItems)
    }

    public mutating func appendGenerated(_ newItems: [CarItem]) {
        let added = Self.occurrences(newItems, in: .generated)
        entries.append(contentsOf: added)
        if isShuffled { shuffleOrder.append(contentsOf: added.map(\.id)) }
        if currentIndex == nil { currentIndex = entries.indices.first }
    }

    public mutating func remove(at index: Int) {
        guard entries.indices.contains(index) else { return }
        let currentID = currentOccurrence?.id
        let removed = entries.remove(at: index)
        shuffleOrder.removeAll { $0 == removed.id }
        currentIndex = currentID.flatMap { self.index(of: $0) }
            ?? (entries.isEmpty ? nil : min(index, entries.count - 1))
    }

    public mutating func setShuffled(_ shuffled: Bool) {
        guard shuffled != isShuffled else { return }
        isShuffled = shuffled
        guard shuffled else {
            shuffleOrder = []
            return
        }
        let currentID = currentOccurrence?.id
        let rest = entries.filter { $0.id != currentID }
        shuffleOrder = (currentID.map { [$0] } ?? [])
            + rest.filter { $0.lane == .manual }.map(\.id)
            + rest.filter { $0.lane == .context }.map(\.id).shuffled()
            + rest.filter { $0.lane == .generated }.map(\.id)
    }

    private static func occurrences(_ items: [CarItem], in lane: QueueLane) -> [QueueOccurrence] {
        items.filter(\.isPlayable).map { QueueOccurrence(item: $0, lane: lane) }
    }

    private func index(of id: UUID) -> Int? {
        entries.firstIndex { $0.id == id }
    }

    private func indexAfterCurrent() -> Int? {
        guard let currentIndex, let current = currentOccurrence else { return nil }
        if isShuffled, let position = shuffleOrder.firstIndex(of: current.id) {
            let next = position + 1
            if shuffleOrder.indices.contains(next) { return index(of: shuffleOrder[next]) }
            return repeatMode == .all ? shuffleOrder.first.flatMap { index(of: $0) } : nil
        }
        let next = currentIndex + 1
        if entries.indices.contains(next) { return next }
        return repeatMode == .all ? entries.indices.first : nil
    }
}
