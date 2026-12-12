import Foundation
import SoundsibleContract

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
    public let generatedBy: PlanIntent?

    public var section: QueueSection? {
        queueSection(lane: lane.rawValue, source: generatedBy?.rawValue ?? "")
    }
}

public struct PlayQueue: Equatable, Sendable {
    public private(set) var entries: [QueueOccurrence]
    public private(set) var currentIndex: Int?
    public var repeatMode: RepeatMode
    public private(set) var isShuffled = false
    public private(set) var contextTitle: String?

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
    public mutating func replaceContext(
        with items: [CarItem], startingAt index: Int, title: String? = nil, shuffled: Bool = false
    ) {
        let requests = upcoming.filter { $0.lane == .manual }
        self = PlayQueue(items: items, startIndex: index, repeatMode: repeatMode)
        contextTitle = title
        if let currentIndex {
            entries.insert(contentsOf: requests, at: currentIndex + 1)
        }
        if shuffled, let current = currentOccurrence {
            isShuffled = true
            shuffleOrder = [current.id] + requests.map(\.id)
                + entries.filter { $0.lane == .context && $0.id != current.id }.map(\.id).shuffled()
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
        (nextOccurrenceAfterCurrent ?? firstRepeatedIndex).map { entries[$0] }
    }

    public var upcoming: [QueueOccurrence] {
        guard let current = currentOccurrence, let currentIndex else { return [] }
        if !isShuffled { return Array(entries[(currentIndex + 1)...]) }
        guard let position = shuffleOrder.firstIndex(of: current.id) else { return [] }
        let ids = shuffleOrder[(position + 1)...]
        let byID = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
        return ids.compactMap { byID[$0] }
    }

    public var repeatsContext: Bool {
        firstRepeatedIndex != nil
    }

    @discardableResult
    public mutating func advanceAfterPlaybackEnded() -> CarItem? {
        if repeatMode == .one { return current }
        return skipForward()
    }

    @discardableResult
    public mutating func skipForward() -> CarItem? {
        if let next = nextOccurrenceAfterCurrent {
            currentIndex = next
        } else if let first = firstRepeatedIndex {
            // Repeat plays another pass of the collection. Requests are one-shot.
            let nextID = entries[first].id
            discard(Set(entries.lazy.filter { $0.lane != .context }.map(\.id)))
            currentIndex = index(of: nextID)
        } else {
            return nil
        }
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
        discardUpcoming(in: .generated)
        appendGenerated(newItems)
    }

    public mutating func clearAutoplay() {
        discard(Set(upcoming.lazy.filter { $0.generatedBy == .autoplay }.map(\.id)))
    }

    /// Build the same short following runway as NORMAL playback on the web.
    /// The station owns candidate selection and order.
    public var autoplayPlanRequest: CommandRequest? {
        guard repeatMode == .off, let currentOccurrence, currentOccurrence.item.kind != "podcast_episode" else {
            return nil
        }
        let future = upcoming
        let generated = future.filter { $0.generatedBy == .autoplay }
        guard !future.contains(where: { $0.item.kind == "podcast_episode" || $0.generatedBy == .radio }),
              shouldPlanAutoplay(deterministic: future.count - generated.count, generated: generated.count)
        else { return nil }
        guard let ref = (future.last ?? currentOccurrence).item.radioRef else { return nil }
        return CommandRequest(
            ref: ref, intent: .autoplay, exclude: planningExclusions, limit: autoplayRunwayTarget - generated.count
        )
    }

    public var planningExclusions: [Ref] {
        let future = upcoming
        let futureIDs = Set(future.map(\.id))
        let recent = entries.lazy.filter { !futureIDs.contains($0.id) }.compactMap { $0.item.radioRef }
        let queued = future.compactMap { $0.item.radioRef }
        return Array((Array(recent.suffix(200)) + queued).suffix(200))
    }

    public mutating func clearRequests() {
        discardUpcoming(in: .manual)
    }

    public mutating func removeContext() {
        discardUpcoming(in: .context)
        contextTitle = nil
        if repeatMode == .all { repeatMode = .off }
    }

    @discardableResult
    public mutating func removeUpcoming(_ id: UUID) -> Bool {
        guard upcoming.contains(where: { $0.id == id }) else { return false }
        discard([id])
        return true
    }

    /// Play this occurrence immediately, and leave the other upcoming
    /// occurrences in the order the listener saw them.
    @discardableResult
    public mutating func playUpcoming(_ id: UUID) -> Bool {
        guard let current = currentOccurrence, let currentIndex,
              upcoming.contains(where: { $0.id == id }),
              let from = index(of: id)
        else { return false }
        let selected = entries.remove(at: from)
        let next = from < currentIndex ? currentIndex : currentIndex + 1
        entries.insert(selected, at: next)
        self.currentIndex = next
        if isShuffled {
            shuffleOrder.removeAll { $0 == id }
            if let position = shuffleOrder.firstIndex(of: current.id) {
                shuffleOrder.insert(id, at: position + 1)
            }
        }
        return true
    }

    /// Only adjacent occurrences in the same lane may trade places. Both IDs
    /// come from the rendered order and can go stale while playback advances.
    @discardableResult
    public mutating func swapUpcoming(_ first: UUID, _ second: UUID) -> Bool {
        let future = upcoming
        guard let a = future.firstIndex(where: { $0.id == first }),
              let b = future.firstIndex(where: { $0.id == second }),
              abs(a - b) == 1, future[a].section == future[b].section,
              let left = index(of: first), let right = index(of: second)
        else { return false }

        if isShuffled, let left = shuffleOrder.firstIndex(of: first),
           let right = shuffleOrder.firstIndex(of: second) {
            shuffleOrder.swapAt(left, right)
        }
        // Context edits while shuffled apply to that pass. Requests and Radio
        // have one order, including when shuffle is switched off mid-track.
        if !isShuffled || future[a].lane != .context {
            entries.swapAt(left, right)
        }
        return true
    }

    private mutating func discardUpcoming(in lane: QueueLane) {
        discard(Set(upcoming.lazy.filter { $0.lane == lane }.map(\.id)))
    }

    private mutating func discard(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        let currentID = currentOccurrence?.id
        entries.removeAll { ids.contains($0.id) }
        shuffleOrder.removeAll { ids.contains($0) }
        currentIndex = currentID.flatMap { index(of: $0) }
    }

    public mutating func appendGenerated(_ newItems: [CarItem], from intent: PlanIntent = .radio) {
        let added = Self.occurrences(newItems, in: .generated, generatedBy: intent)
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
        if !shuffled, let current = currentOccurrence,
           let position = shuffleOrder.firstIndex(of: current.id) {
            let byID = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
            let heard = shuffleOrder[...position].compactMap { byID[$0] }
            let remainingIDs = Set(shuffleOrder[(position + 1)...])
            let remaining = Dictionary(grouping: entries.filter { remainingIDs.contains($0.id) }, by: \.lane)
            entries = heard + [QueueLane.manual, .context, .generated].flatMap { remaining[$0] ?? [] }
            currentIndex = heard.count - 1
        }
        isShuffled = shuffled
        guard shuffled else {
            shuffleOrder = []
            return
        }
        guard let currentIndex else { return }
        let rest = entries[(currentIndex + 1)...]
        shuffleOrder = entries[...currentIndex].map(\.id)
            + rest.filter { $0.lane == .manual }.map(\.id)
            + rest.filter { $0.lane == .context }.map(\.id).shuffled()
            + rest.filter { $0.lane == .generated }.map(\.id)
    }

    private static func occurrences(
        _ items: [CarItem], in lane: QueueLane, generatedBy: PlanIntent? = nil
    ) -> [QueueOccurrence] {
        items.filter(\.isPlayable).map { QueueOccurrence(item: $0, lane: lane, generatedBy: generatedBy) }
    }

    private func index(of id: UUID) -> Int? {
        entries.firstIndex { $0.id == id }
    }

    private var firstRepeatedIndex: Int? {
        guard repeatMode == .all, currentIndex != nil else { return nil }
        if isShuffled {
            let contextIDs = Set(entries.lazy.filter { $0.lane == .context }.map(\.id))
            return shuffleOrder.first(where: { contextIDs.contains($0) }).flatMap { index(of: $0) }
        }
        return entries.firstIndex { $0.lane == .context }
    }

    private var nextOccurrenceAfterCurrent: Int? {
        guard let currentIndex, let current = currentOccurrence else { return nil }
        if isShuffled, let position = shuffleOrder.firstIndex(of: current.id) {
            let next = position + 1
            if shuffleOrder.indices.contains(next) { return index(of: shuffleOrder[next]) }
            return nil
        }
        let next = currentIndex + 1
        if entries.indices.contains(next) { return next }
        return nil
    }
}
