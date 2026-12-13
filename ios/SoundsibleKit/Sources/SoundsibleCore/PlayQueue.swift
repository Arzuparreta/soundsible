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
    public let id: UUID
    public let item: CarItem
    public let lane: QueueLane
    public let generatedBy: PlanIntent?
    public let remoteID: String?
    public let djRouteKind: DjRouteKind?
    public let djOwnerQueueID: String?

    public var queueID: String { remoteID ?? id.uuidString }

    public var section: QueueSection? {
        queueSection(lane: lane.rawValue, source: generatedBy?.rawValue ?? "")
    }

    public init(
        id: UUID = UUID(),
        item: CarItem,
        lane: QueueLane,
        generatedBy: PlanIntent? = nil,
        remoteID: String? = nil,
        djRouteKind: DjRouteKind? = nil,
        djOwnerQueueID: String? = nil
    ) {
        self.id = id
        self.item = item
        self.lane = lane
        self.generatedBy = generatedBy
        self.remoteID = remoteID
        self.djRouteKind = djRouteKind
        self.djOwnerQueueID = djOwnerQueueID
    }
}

public struct ImportedPlaybackSession: Equatable, Sendable {
    public let queue: PlayQueue
    public let positionSec: Double
    public let isPlaying: Bool
    public let mode: String
    public let radioSeed: [String: JSONValue]?
    public let autoWorkspace: [String: JSONValue]?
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

    public init(
        occurrences: [QueueOccurrence],
        currentIndex: Int?,
        repeatMode: RepeatMode = .off,
        isShuffled: Bool = false,
        contextTitle: String? = nil
    ) {
        self.entries = occurrences
        if let currentIndex, occurrences.indices.contains(currentIndex) {
            self.currentIndex = currentIndex
        } else {
            self.currentIndex = occurrences.isEmpty ? nil : 0
        }
        self.repeatMode = repeatMode
        self.contextTitle = contextTitle
        if isShuffled {
            setShuffled(true)
        }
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

    public func occurrence(byQueueID rawID: String) -> QueueOccurrence? {
        entries.first {
            $0.queueID == rawID || $0.id.uuidString.caseInsensitiveCompare(rawID) == .orderedSame
        }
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

    /// Move an upcoming occurrence before another upcoming occurrence in the same lane/section
    /// (or to the end of its section when `before` is nil).
    @discardableResult
    public mutating func moveUpcoming(_ queueID: UUID, before beforeID: UUID?) -> Bool {
        guard queueID != beforeID else { return false }
        let future = upcoming
        guard let moved = future.first(where: { $0.id == queueID }) else { return false }

        if let beforeID {
            guard let target = future.first(where: { $0.id == beforeID }),
                  target.section == moved.section else { return false }
            if isShuffled {
                guard let fromPos = shuffleOrder.firstIndex(of: queueID) else { return false }
                let element = shuffleOrder.remove(at: fromPos)
                guard let toPos = shuffleOrder.firstIndex(of: beforeID) else { return false }
                shuffleOrder.insert(element, at: toPos)
            }
            if !isShuffled || moved.lane != .context {
                guard let current = currentOccurrence,
                      let from = index(of: queueID) else { return false }
                let element = entries.remove(at: from)
                guard let to = index(of: beforeID) else { return false }
                entries.insert(element, at: to)
                currentIndex = index(of: current.id)
            }
            return true
        }

        let sectionItems = future.filter { $0.section == moved.section }
        guard let lastInSection = sectionItems.last, lastInSection.id != queueID else { return false }
        if isShuffled {
            guard let fromPos = shuffleOrder.firstIndex(of: queueID) else { return false }
            let element = shuffleOrder.remove(at: fromPos)
            guard let anchorPos = shuffleOrder.firstIndex(of: lastInSection.id) else { return false }
            shuffleOrder.insert(element, at: anchorPos + 1)
        }
        if !isShuffled || moved.lane != .context {
            guard let current = currentOccurrence,
                  let from = index(of: queueID) else { return false }
            let element = entries.remove(at: from)
            guard let anchor = index(of: lastInSection.id) else { return false }
            entries.insert(element, at: anchor + 1)
            currentIndex = index(of: current.id)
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

    // MARK: - Session serialization (`docs/internal/remote/CONTRACT.md`)

    public func exportSession(
        positionSec: Double,
        isPlaying: Bool,
        mode: String = "now_playing",
        radioSeed: [String: JSONValue]? = nil,
        autoWorkspace: [String: JSONValue]? = nil
    ) -> [String: JSONValue]? {
        guard let currentIndex, entries.indices.contains(currentIndex) else { return nil }
        let start = max(0, currentIndex - 5)
        let end = min(entries.count, currentIndex + 41)
        let slice = entries[start..<end].map { Self.wireEntry(for: $0) }
        var session: [String: JSONValue] = [
            "v": .number(1),
            "mode": .string(mode),
            "queue": .array(slice.map { .object($0) }),
            "index": .number(Double(currentIndex - start)),
            "shuffle": .bool(isShuffled),
            "repeat": .string(repeatMode.rawValue),
            "auto": autoWorkspace.map { .object($0) } ?? .null,
        ]
        if let contextTitle, !contextTitle.isEmpty {
            session["context_title"] = .string(contextTitle)
        }
        if let radioSeed {
            session["radio_seed"] = .object(radioSeed)
        }
        let currentTrack = Self.wireTrack(for: entries[currentIndex].item)
        return [
            "track_id": .string(entries[currentIndex].item.trackID ?? entries[currentIndex].item.id),
            "track": .object(currentTrack),
            "position_sec": .number(max(0, positionSec)),
            "is_playing": .bool(isPlaying),
            "session": .object(session),
        ]
    }

    public static func importSession(
        _ state: [String: JSONValue],
        collection: SyncCollection? = nil
    ) -> ImportedPlaybackSession? {
        let rawPos: Double
        if case let .number(pos)? = state["position_sec"], pos.isFinite {
            rawPos = min(max(0, pos), 604_800)
        } else {
            rawPos = 0
        }
        let isPlaying: Bool
        if case let .bool(playing)? = state["is_playing"] {
            isPlaying = playing
        } else {
            isPlaying = false
        }

        let sessionObject: [String: JSONValue]? = {
            if case let .object(obj)? = state["session"] { return obj }
            if case .array? = state["queue"] { return state }
            return nil
        }()

        if let session = sessionObject,
           case let .array(rawQueue)? = session["queue"],
           !rawQueue.isEmpty {
            var seenIDs: Set<String> = []
            var occurrences: [QueueOccurrence] = []
            for entryVal in rawQueue.prefix(46) {
                guard case let .object(entry) = entryVal,
                      let item = CarItem.fromWireTrack(entry, collection: collection) else { continue }
                let rawQueueID = stringValue(entry["queueId"])
                let queueID = (rawQueueID?.isEmpty == false) ? rawQueueID! : UUID().uuidString
                guard seenIDs.insert(queueID).inserted else { return nil }
                let uuid = UUID(uuidString: queueID) ?? UUID()
                let lane = QueueLane(rawValue: stringValue(entry["queueLane"]) ?? "manual") ?? .manual
                let source = stringValue(entry["queueSource"]) ?? "library"
                let intent: PlanIntent? = switch source {
                case "radio": .radio
                case "autoplay": .autoplay
                default: nil
                }
                var routeKind: DjRouteKind?
                var ownerID: String?
                if case let .object(routeObj)? = entry["autoRoute"] {
                    if let kind = stringValue(routeObj["kind"]) {
                        routeKind = DjRouteKind(rawValue: kind)
                    }
                    ownerID = stringValue(routeObj["ownerQueueId"])
                }
                occurrences.append(
                    QueueOccurrence(
                        id: uuid,
                        item: item,
                        lane: lane,
                        generatedBy: intent,
                        remoteID: queueID,
                        djRouteKind: routeKind,
                        djOwnerQueueID: ownerID
                    )
                )
            }
            guard !occurrences.isEmpty else { return nil }
            let rawIdx: Int = {
                if case let .number(num)? = session["index"], num.isFinite { return Int(num) }
                return 0
            }()
            let clampedIdx = min(max(0, rawIdx), occurrences.count - 1)
            let repeatMode = RepeatMode(rawValue: stringValue(session["repeat"]) ?? "off") ?? .off
            let shuffled: Bool
            if case let .bool(shuf)? = session["shuffle"] { shuffled = shuf } else { shuffled = false }
            let mode = stringValue(session["mode"]) ?? "now_playing"
            let title = stringValue(session["context_title"])
            let radioSeed: [String: JSONValue]? = {
                if case let .object(obj)? = session["radio_seed"] { return obj }
                return nil
            }()
            let autoWorkspace: [String: JSONValue]? = {
                if case let .object(obj)? = session["auto"] { return obj }
                return nil
            }()
            let queue = PlayQueue(
                occurrences: occurrences,
                currentIndex: clampedIdx,
                repeatMode: repeatMode,
                isShuffled: shuffled,
                contextTitle: title
            )
            return ImportedPlaybackSession(
                queue: queue,
                positionSec: rawPos,
                isPlaying: isPlaying,
                mode: mode,
                radioSeed: radioSeed,
                autoWorkspace: autoWorkspace
            )
        }

        if case let .object(track)? = state["track"],
           let item = CarItem.fromWireTrack(track, collection: collection) {
            return ImportedPlaybackSession(
                queue: PlayQueue(items: [item], startIndex: 0),
                positionSec: rawPos,
                isPlaying: isPlaying,
                mode: "now_playing",
                radioSeed: nil,
                autoWorkspace: nil
            )
        }
        return nil
    }

    public static func wireTrack(for item: CarItem) -> [String: JSONValue] {
        let ref = MediaAccess.ref(from: item.streamURL) ?? item.id
        let isPodcast = item.kind == "podcast_episode" || ref.hasPrefix("episode:")
        let keys = item.collectionKeys ?? []
        let videoKey = keys.first(where: { $0.hasPrefix("yt:") }).map { String($0.dropFirst(3)) }
            ?? item.listeningEvidence?.youtubeID
        let isPreview = ref.hasPrefix("catalog_track:")
            || item.streamURL?.hasPrefix("/api/preview/stream/") == true
            || (item.trackID == nil && videoKey != nil)
        let trackID = item.trackID ?? item.id
        var dict: [String: JSONValue] = [
            "id": .string(isPreview ? (videoKey ?? trackID) : trackID),
            "source": .string((isPreview || isPodcast && ref.hasPrefix("episode:")) ? "preview" : "local"),
            "title": .string(item.title),
            "artist": .string(item.artist),
            "album": .string(item.album),
        ]
        if let duration = item.durationSec, duration >= 0 {
            dict["duration"] = .number(Double(duration))
        }
        if let itemID = item.itemID {
            dict["item_id"] = .string(itemID)
        }
        if let videoKey, !videoKey.isEmpty {
            dict["youtube_id"] = .string(videoKey)
        }
        if let lufs = item.loudnessLufs {
            dict["loudness_lufs"] = .number(lufs)
        }
        if let peak = item.loudnessPeakDbtp {
            dict["loudness_peak_dbtp"] = .number(peak)
        }
        if ref.hasPrefix("catalog_track:") {
            dict["media_ref"] = .string(ref)
        }
        if isPodcast {
            dict["media_kind"] = .string("podcast_episode")
            if let enclosure = item.podcastProgressKeys?.first(where: { $0.count == 2 && $0[0] == "enclosure" })?.last {
                dict["podcast_enclosure_url"] = .string(enclosure)
            }
            if let guid = item.podcastProgressKeys?.first(where: { $0.count == 3 && $0[0] == "feed" })?.last {
                dict["podcast_episode_guid"] = .string(guid)
            }
            if let feed = item.podcastProgressKeys?.first(where: { $0.count == 3 && $0[0] == "subscription" })?[1] {
                dict["podcast_feed_id"] = .string(feed)
            }
        }
        return dict
    }

    private static func wireEntry(for occurrence: QueueOccurrence) -> [String: JSONValue] {
        var dict = wireTrack(for: occurrence.item)
        dict["queueId"] = .string(occurrence.queueID)
        dict["queueLane"] = .string(occurrence.lane.rawValue)
        let queueSource: String = {
            if let kind = occurrence.djRouteKind {
                _ = kind
                return "auto_mode"
            }
            switch occurrence.generatedBy {
            case .radio: return "radio"
            case .autoplay: return "autoplay"
            default: return "library"
            }
        }()
        dict["queueSource"] = .string(queueSource)
        if let routeKind = occurrence.djRouteKind {
            var routeObj: [String: JSONValue] = [
                "kind": .string(routeKind.rawValue),
                "placement": .string(routeKind == .user ? "fixed" : "dj"),
            ]
            if let owner = occurrence.djOwnerQueueID {
                routeObj["ownerQueueId"] = .string(owner)
            }
            dict["autoRoute"] = .object(routeObj)
        }
        return dict
    }

    private static func stringValue(_ value: JSONValue?) -> String? {
        guard case let .string(raw)? = value else { return nil }
        return raw
    }
}

extension CarItem {
    /// Convert a remote wire track (`shared/remote/CONTRACT.md`) into a local playable `CarItem`,
    /// preferring an exact match in `collection` when one is synced.
    public static func fromWireTrack(
        _ raw: [String: JSONValue],
        collection: SyncCollection? = nil
    ) -> CarItem? {
        func str(_ key: String) -> String? {
            guard case let .string(value)? = raw[key] else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        func num(_ key: String) -> Double? {
            guard case let .number(value)? = raw[key], value.isFinite else { return nil }
            return value
        }

        guard let id = str("id"), let title = str("title") else { return nil }
        if let synced = collection?.song(sourceID: id) {
            return collection?.playable(synced)
        }

        let artist = str("artist") ?? ""
        let album = str("album") ?? ""
        let itemID = str("item_id")
        let source = str("source") ?? "local"
        let youtubeID = str("youtube_id")
        let mediaKind = str("media_kind") ?? "track"
        let isPodcast = mediaKind == "podcast_episode"
        let mediaRef = str("media_ref")
        let enclosure = str("podcast_enclosure_url")
        let episodeGUID = str("podcast_episode_guid")
        let feedID = str("podcast_feed_id")
        let durationSec = num("duration").flatMap { $0 >= 0 ? Int($0.rounded(.towardZero)) : nil }
        let lufs = num("loudness_lufs")
        let peak = num("loudness_peak_dbtp")

        var pendingCatalogID: String?
        if case let .object(pending)? = raw["pendingResolve"],
           case let .string(catID)? = pending["catalogItemId"],
           !catID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            pendingCatalogID = catID
        }

        let resolvedRef: Ref?
        if let mediaRef, !mediaRef.isEmpty {
            resolvedRef = mediaRef
        } else if let pendingCatalogID {
            resolvedRef = pendingCatalogID.hasPrefix("catalog_track:") ? pendingCatalogID : "catalog_track:\(pendingCatalogID)"
        } else if isPodcast, let guid = episodeGUID ?? Optional(id) {
            resolvedRef = "episode:\(guid)"
        } else if source == "local" {
            resolvedRef = "file:\(id)"
        } else if let itemID {
            resolvedRef = "item:\(itemID)"
        } else {
            resolvedRef = nil
        }

        let streamURL: String? = {
            if let resolvedRef {
                return MediaAccess.prefix + resolvedRef
            }
            if source == "preview",
               let vid = youtubeID ?? (YouTubeInput.videoID(id, allowVideoID: true) == id ? id : nil) {
                return "/api/preview/stream/\(vid)"
            }
            return nil
        }()

        let artworkURL: String? = {
            if let resolvedRef {
                return MediaAccess.prefix + resolvedRef + "/artwork"
            }
            return nil
        }()

        let podcastKeys: [[String]]? = isPodcast ? PodcastProgressStore.episodeKeys(
            enclosure: enclosure,
            feed: feedID,
            subscription: feedID,
            guid: episodeGUID ?? id
        ) : nil

        let collectionKeys: [String]? = youtubeID.map { ["yt:\($0)"] }
        let evidence = ListeningEvidence(
            youtubeID: youtubeID ?? (source == "preview" && !isPodcast ? id : nil),
            podcastFeedID: feedID,
            podcastEpisodeID: episodeGUID
        )

        return CarItem(
            id: itemID ?? id,
            kind: isPodcast ? "podcast_episode" : "track",
            trackID: source == "local" ? id : nil,
            itemID: itemID,
            title: title,
            subtitle: [artist, album].filter { !$0.isEmpty }.joined(separator: " - "),
            artist: artist,
            album: album,
            durationSec: durationSec,
            artworkURL: artworkURL,
            streamURL: streamURL,
            collectionKeys: collectionKeys,
            loudnessLufs: lufs,
            loudnessPeakDbtp: peak,
            podcastProgressKeys: podcastKeys,
            listeningEvidence: evidence,
            isBrowsable: false,
            isPlayable: streamURL != nil
        )
    }
}
