import Foundation
import SoundsibleContract
import SoundsibleCore

/// Edits a playing DJ route: placing requests, promoting and avoiding
/// entries, repairing it after a skip and re-planning its direction.
@MainActor
final class DjRouteEditor: PlaybackCollaborator {
    weak var playerRef: PlaybackController?

    private var dj: DjController { player.dj }
    private var refillTask: Task<Void, Never>?
    private var refillTaskID: UUID?
    private var exhaustedRefillKey: String?

    func cancelRefill() {
        refillTask?.cancel()
        refillTask = nil
        refillTaskID = nil
        exhaustedRefillKey = nil
    }

    private func identityKeys(for item: PlayableItem) -> Set<String> {
        var keys: Set<String> = [item.id]
        if let trackID = item.trackID, !trackID.isEmpty { keys.insert(trackID) }
        if let itemID = item.itemID, !itemID.isEmpty { keys.insert(itemID) }
        if let yt = item.listeningEvidence?.youtubeID, !yt.isEmpty { keys.insert(yt) }
        return keys
    }

    private func currentIdentityKeys(including anchor: PlayableItem?) -> Set<String> {
        var keys: Set<String> = []
        for entry in dj.session.route {
            keys.formUnion(identityKeys(for: entry.item))
        }
        for item in dj.session.heard {
            keys.formUnion(identityKeys(for: item))
        }
        if let anchor {
            keys.formUnion(identityKeys(for: anchor))
        }
        return keys
    }

    private func refillInputKey(anchor: PlayableItem, exclude: [String]) -> String {
        let sourceIDs = dj.session.sources.map(\.id).joined(separator: ",")
        let anchorID = anchor.trackID ?? anchor.itemID ?? anchor.id
        return "\(sourceIDs)|\(anchorID)|\(exclude.sorted().joined(separator: ","))"
    }

    /// Extends the route ahead of time when few tracks remain so skipping
    /// to the end does not stall between planned segments.
    func refillWhenNeeded() {
        let player = self.player
        guard refillTask == nil,
              dj.session.needsRefill,
              player.client != nil, player.connection != nil,
              let anchor = dj.session.route.last?.item ?? player.current else {
            return
        }
        let exclude = Array(currentIdentityKeys(including: anchor))
        let inputKey = refillInputKey(anchor: anchor, exclude: exclude)
        // A route that ran dry may still ask for the library once its last song
        // is playing, so the continuation is ready before the music stops.
        guard exhaustedRefillKey != "\(inputKey):recovery",
              exhaustedRefillKey != inputKey || dj.session.remainingCount == 0 else { return }
        startRefillTask(anchor: anchor, exclude: exclude, inputKey: inputKey)
    }

    /// Called when the last track in the route finishes playing: lets any
    /// in-flight plan land and auto-advance, or starts one immediately. No song
    /// remains, so exhaustion continues from the station's library recovery.
    func refillAfterEnded() {
        guard dj.session.isActive else {
            dj.waiting = false
            return
        }
        if refillTask != nil || dj.session.repairInFlight || dj.session.pendingDirection {
            return
        }
        guard player.client != nil, player.connection != nil,
              let anchor = dj.session.route.last?.item ?? player.current else {
            dj.waiting = false
            return
        }
        let exclude = Array(currentIdentityKeys(including: anchor))
        let inputKey = refillInputKey(anchor: anchor, exclude: exclude)
        guard exhaustedRefillKey != "\(inputKey):recovery" else {
            dj.waiting = false
            return
        }
        startRefillTask(anchor: anchor, exclude: exclude, inputKey: inputKey)
    }

    private func startRefillTask(
        anchor: PlayableItem,
        exclude: [String],
        inputKey: String
    ) {
        let player = self.player
        guard let client = player.client, let station = player.connection else {
            dj.waiting = false
            return
        }
        let epoch = dj.sessionEpoch
        dj.session.segmentIndex += 1
        let segmentIndex = dj.session.segmentIndex
        let taskID = UUID()
        refillTaskID = taskID
        refillTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.refillTaskID == taskID {
                    self.refillTask = nil
                    self.refillTaskID = nil
                }
            }
            do {
                var usedRecovery = false
                var response = try await client.djWork.plan(
                    sources: self.dj.wireSources,
                    seed: anchor.djSourceTrack,
                    heard: self.dj.session.heard.map(\.djSourceTrack),
                    sourcePolicy: "explicit",
                    exclude: exclude,
                    limit: 8,
                    segmentIndex: segmentIndex,
                    recovery: false,
                    using: station
                )
                guard !Task.isCancelled, self.refillTaskID == taskID,
                      self.dj.session.isActive, self.dj.sessionEpoch == epoch else { return }
                var appended = self.mapNewEntries(from: response, anchor: anchor)
                let temporary = response.warming == true || response.emptyReason == .temporaryFailure || response.degraded
                // Read now, not when the request left: the last songs may have
                // played while it was in flight.
                if appended.isEmpty, !temporary, self.dj.session.remainingCount == 0 {
                    usedRecovery = true
                    response = try await client.djWork.plan(
                        sources: self.dj.wireSources,
                        seed: anchor.djSourceTrack,
                        heard: self.dj.session.heard.map(\.djSourceTrack),
                        sourcePolicy: "explicit",
                        exclude: exclude,
                        limit: 8,
                        segmentIndex: segmentIndex,
                        recovery: true,
                        using: station
                    )
                    guard !Task.isCancelled, self.refillTaskID == taskID,
                          self.dj.session.isActive, self.dj.sessionEpoch == epoch else { return }
                    appended = self.mapNewEntries(from: response, anchor: anchor)
                }
                guard !appended.isEmpty else {
                    let finalTemporary = response.warming == true || response.emptyReason == .temporaryFailure || response.degraded
                    if finalTemporary {
                        if self.dj.session.remainingCount == 0 {
                            self.dj.session.phase = .degraded
                        }
                    } else {
                        self.exhaustedRefillKey = usedRecovery ? "\(inputKey):recovery" : inputKey
                        if self.dj.session.remainingCount == 0 {
                            self.dj.session.phase = .exhausted
                        }
                    }
                    self.dj.waiting = false
                    return
                }
                self.exhaustedRefillKey = nil
                self.dj.lastError = nil
                self.dj.session.route.append(contentsOf: appended)
                self.dj.session.phase = response.degraded ? .degraded : .ready
                self.apply(keepingCurrent: self.player.queue.currentOccurrence)
            } catch {
                guard !(error is CancellationError), self.dj.session.isActive, self.dj.sessionEpoch == epoch else { return }
                Log.dj.error("DJ route refill failed: \(error.localizedDescription, privacy: .public)")
                self.dj.lastError = error.localizedDescription
                if self.dj.session.remainingCount == 0 {
                    self.dj.session.phase = .degraded
                }
                self.dj.waiting = false
            }
        }
    }

    private func mapNewEntries(from response: DjRouteResponse, anchor: PlayableItem) -> [DjRouteEntry] {
        let collection = player.collection
        var seen = currentIdentityKeys(including: anchor)
        let fromKey = anchor.trackID ?? anchor.itemID ?? anchor.id
        return response.items.compactMap { item in
            guard let routeItem = item.playbackItem(collection: collection) else { return nil }
            let keys = identityKeys(for: routeItem)
            guard keys.isDisjoint(with: seen) else { return nil }
            seen.formUnion(keys)
            return DjRouteEntry(
                queueID: item.requestId ?? UUID().uuidString,
                item: routeItem,
                kind: item.routeKind ?? .generated,
                proposal: DjTransitionProposal(fromKey: fromKey, transition: item.transition),
                toAnalysis: item.analysis,
                sourceSetLabel: item.sourceSetLabel,
                reason: item.reason
            )
        }
    }

    func place(tracks: [PlayableItem], beforeQueueID: String?) async throws {
        let player = self.player
        let playable = tracks.filter(\.isPlayable)
        guard !playable.isEmpty else { return }
        guard dj.session.isActive else {
            player.upcoming.request(playable[0], playNext: beforeQueueID != nil)
            return
        }
        guard let client = player.client, let station = player.connection else { return }
        let seedItem = dj.session.route.last(where: { $0.queueID == dj.session.currentQueueID })?.item ?? player.current
        guard let seedItem else { return }

        let collection = player.collection
        let requests: [DjPlacementRequestEntry] = playable.map { item in
            DjPlacementRequestEntry(
                track: item.djSourceTrack,
                requestedQueueId: UUID().uuidString,
                beforeQueueId: beforeQueueID
            )
        }
        let epoch = dj.sessionEpoch
        let placements = try await client.djWork.placeGroup(
            seed: seedItem.djSourceTrack,
            route: dj.session.route.map(\.routeOccurrenceInput),
            requests: requests,
            exclude: dj.session.heard.map(\.djSourceTrack).map(\.id),
            using: station
        )
        guard dj.session.isActive, dj.sessionEpoch == epoch else { return }

        var route = dj.session.route
        let floor = dj.session.editableFromIndex - 1
        for placement in placements {
            let insertIdx = DjRoutePolicy.requestInsertion(
                rows: route.map(\.policyRow),
                floor: max(-1, floor),
                before: placement.beforeQueueId
            )
            let inserted = placement.items.compactMap { item -> DjRouteEntry? in
                guard let routeItem = item.playbackItem(collection: collection) else { return nil }
                return DjRouteEntry(
                    queueID: item.queueId ?? UUID().uuidString,
                    item: routeItem,
                    kind: DjRouteKind(rawValue: item.routeKind.rawValue),
                    ownerQueueID: item.ownerQueueId,
                    proposal: DjTransitionProposal(fromKey: seedItem.trackID ?? seedItem.id, transition: item.transition),
                    toAnalysis: item.analysis,
                    sourceSetLabel: item.sourceSetLabel,
                    reason: item.reason
                )
            }
            let safeIdx = min(max(dj.session.editableFromIndex, insertIdx), route.count)
            route.insert(contentsOf: inserted, at: safeIdx)
        }
        dj.session.route = route
        apply(keepingCurrent: player.queue.currentOccurrence)
    }

    @discardableResult
    func promote(queueID: String) -> Bool {
        guard dj.session.isActive else { return false }
        let rows = dj.session.route.map(\.policyRow)
        let editable = dj.session.editableFromIndex
        let beforeKey = dj.session.route.indices.contains(editable) ? dj.session.route[editable].queueID : nil
        guard let orderedKeys = DjRoutePolicy.moveBefore(
            rows: rows,
            target: queueID,
            before: beforeKey,
            floor: max(-1, editable - 1)
        ) else {
            return false
        }
        let byKey = Dictionary(uniqueKeysWithValues: dj.session.route.map { ($0.queueID, $0) })
        dj.session.route = orderedKeys.compactMap { byKey[$0] }
        apply(keepingCurrent: player.queue.currentOccurrence)
        return true
    }

    @discardableResult
    func avoid(queueID: String) async -> Bool {
        guard dj.session.isActive else { return false }
        let rows = dj.session.route.map(\.policyRow)
        let removedKeys = Set(DjRoutePolicy.removed(rows: rows, target: queueID))
        guard !removedKeys.isEmpty else { return false }
        guard removedKeys.isDisjoint(with: dj.session.protectedKeys) else { return false }
        dj.session.route.removeAll { removedKeys.contains($0.queueID) }
        apply(keepingCurrent: player.queue.currentOccurrence)
        await repair()
        return true
    }

    func repair() async {
        // Nothing after the songs already locked in: there is no window to
        // re-seam, and the station refuses an empty one. Plan the route again.
        if dj.session.isActive, dj.session.route.count <= dj.session.editableFromIndex {
            dj.lastError = nil
            await replan()
            return
        }
        let player = self.player
        guard dj.session.isActive, !dj.session.repairInFlight,
              let client = player.client, let station = player.connection,
              let seed = player.current else { return }
        dj.session.repairInFlight = true
        defer { dj.session.repairInFlight = false }
        dj.session.phase = .repairing

        let editable = min(dj.session.editableFromIndex, dj.session.route.count)
        let lockedPrefix = Array(dj.session.route.prefix(editable))
        let futureSlice = Array(dj.session.route.dropFirst(editable))
        let exclude = Set(dj.session.heard.compactMap { $0.trackID ?? $0.id } + lockedPrefix.compactMap { $0.item.trackID ?? $0.item.id })
        let anchorItem = lockedPrefix.last?.item ?? seed

        let epoch = dj.sessionEpoch
        do {
            let response = try await client.djWork.repair(
                seed: anchorItem.djSourceTrack,
                route: futureSlice.map(\.routeOccurrenceInput),
                exclude: Array(exclude),
                limit: 8,
                using: station
            )
            guard dj.session.isActive, dj.sessionEpoch == epoch else { return }
            let collection = player.collection
            let repairedTail = response.items.compactMap { item -> DjRouteEntry? in
                guard let routeItem = item.playbackItem(collection: collection) else { return nil }
                return DjRouteEntry(
                    queueID: item.queueId ?? UUID().uuidString,
                    item: routeItem,
                    kind: item.routeKind,
                    ownerQueueID: item.ownerQueueId,
                    proposal: DjTransitionProposal(fromKey: anchorItem.trackID ?? anchorItem.id, transition: item.transition),
                    toAnalysis: item.analysis,
                    sourceSetLabel: item.sourceSetLabel,
                    reason: item.reason
                )
            }
            dj.session.route = lockedPrefix + repairedTail
            dj.session.phase = response.degraded ? .degraded : (repairedTail.isEmpty ? .exhausted : .ready)
            if repairedTail.isEmpty { dj.waiting = false }
            apply(keepingCurrent: player.queue.currentOccurrence)
        } catch {
            guard !(error is CancellationError), dj.session.isActive, dj.sessionEpoch == epoch else { return }
            Log.dj.error("DJ route repair failed: \(error.localizedDescription, privacy: .public)")
            dj.lastError = error.localizedDescription
            dj.session.phase = .degraded
            dj.waiting = false
        }
    }

    /// Plans again from the current track: the web's Retry on a route that
    /// came back with nothing to play next.
    func retryPlan() async {
        guard dj.session.isActive, !dj.session.pendingDirection else { return }
        dj.lastError = nil
        dj.session.phase = .starting
        await replan()
        if dj.session.isActive, dj.session.phase == .starting {
            // The plan failed: `replan` kept the reason in `lastError`.
            dj.session.phase = .degraded
        }
    }

    func replan() async {
        let player = self.player
        guard dj.session.isActive, !dj.session.pendingDirection,
              let client = player.client, let station = player.connection else {
            dj.waiting = false
            return
        }
        cancelRefill()
        dj.session.pendingDirection = true
        defer { dj.session.pendingDirection = false }

        let epoch = dj.sessionEpoch
        let anchor = player.current
        do {
            dj.session.segmentIndex += 1
            let response = try await client.djWork.plan(
                sources: dj.wireSources,
                seed: anchor?.djSourceTrack,
                heard: dj.session.heard.map(\.djSourceTrack),
                sourcePolicy: "explicit",
                exclude: Array(currentIdentityKeys(including: anchor)),
                limit: 8,
                segmentIndex: dj.session.segmentIndex,
                using: station
            )
            guard dj.session.isActive, dj.sessionEpoch == epoch else { return }
            let collection = player.collection
            let editable = min(dj.session.editableFromIndex, dj.session.route.count)
            let locked = Array(dj.session.route.prefix(editable))
            let previousFuture = Array(dj.session.route.dropFirst(editable))
            let newEntries = response.items.compactMap { item -> DjRouteEntry? in
                guard let routeItem = item.playbackItem(collection: collection) else { return nil }
                return DjRouteEntry(
                    queueID: item.requestId ?? UUID().uuidString,
                    item: routeItem,
                    kind: item.routeKind ?? .generated,
                    proposal: DjTransitionProposal(fromKey: anchor?.trackID ?? anchor?.id ?? "", transition: item.transition),
                    toAnalysis: item.analysis,
                    sourceSetLabel: item.sourceSetLabel,
                    reason: item.reason
                )
            }
            if let mergedKeys = DjRoutePolicy.replan(
                previous: previousFuture.map(\.policyRow),
                generated: newEntries.map(\.policyRow)
            ) {
                let byKey = Dictionary(uniqueKeysWithValues: (previousFuture + newEntries).map { ($0.queueID, $0) })
                dj.session.route = locked + mergedKeys.compactMap { byKey[$0] }
            } else {
                dj.session.route = locked + newEntries
            }
            // Only what comes after the locked songs is a route to play next.
            let upcoming = dj.session.route.count - locked.count
            dj.session.phase = response.degraded ? .degraded : (upcoming <= 0 ? .exhausted : .ready)
            if upcoming <= 0 { dj.waiting = false }
            apply(keepingCurrent: player.queue.currentOccurrence)
        } catch {
            guard !(error is CancellationError), dj.session.isActive, dj.sessionEpoch == epoch else { return }
            Log.dj.error("DJ direction replan failed: \(error.localizedDescription, privacy: .public)")
            dj.lastError = error.localizedDescription
            dj.waiting = false
        }
    }

    func apply(keepingCurrent: QueueOccurrence?) {
        let player = self.player
        let currentKey = keepingCurrent?.queueID ?? dj.session.currentQueueID
        var newOccurrences: [QueueOccurrence] = []
        var newIndex: Int?
        for (idx, entry) in dj.session.route.enumerated() {
            let occ = QueueOccurrence(
                id: UUID(uuidString: entry.queueID) ?? UUID(),
                item: entry.item,
                lane: entry.kind == .user ? .manual : .generated,
                generatedBy: nil,
                remoteID: entry.queueID,
                djRouteKind: entry.kind,
                djOwnerQueueID: entry.ownerQueueID
            )
            if occ.queueID == currentKey {
                newIndex = idx
            }
            newOccurrences.append(occ)
        }
        player.queue = PlayQueue(occurrences: newOccurrences, currentIndex: newIndex, repeatMode: .off)
        if dj.waiting, !newOccurrences.isEmpty {
            if player.queue.advanceAfterPlaybackEnded() != nil {
                dj.waiting = false
                player.startCurrent()
                return
            }
            if newIndex == nil {
                player.queue = PlayQueue(occurrences: newOccurrences, currentIndex: 0, repeatMode: .off)
                dj.waiting = false
                player.startCurrent()
                return
            }
        }
        player.preloadUpNext()
        dj.seams.syncWorkRunway()
        dj.seams.refineUpcomingTransitionIfNeeded()
        player.presence.publishState()
    }

    func syncFromQueue() {
        guard dj.session.isActive else { return }
        if let qid = player.queue.currentOccurrence?.queueID {
            dj.session.currentQueueID = qid
        }
    }
}
