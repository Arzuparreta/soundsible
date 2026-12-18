import Foundation
import SoundsibleContract
import SoundsibleCore

extension PlayerModel {
    // MARK: - Session Lifecycle

    func startDj(tracks: [PlayableItem], label: String) async throws {
        guard let client, let station = connection else { throw SoundsibleError.notConfigured }
        let playable = tracks.filter(\.isPlayable)
        guard !playable.isEmpty else { return }

        cancelDjTasks()
        clearRadio()
        resetAutoplay()
        client.djWork.beginSession()

        var nextState = DjSessionState()
        nextState.isActive = true
        nextState.phase = .starting
        nextState.mixing = djMixingEnabled
        nextState.currentQueueID = nil
        let source = nextState.addSource(label: label, tracks: playable)
        djSession = nextState
        djError = nil
        djRefinedTransitionPair = nil

        let collection = collectionProvider?()
        let wireSources = djSession.sources.map { src in
            DjSourceInput(
                id: src.id,
                label: src.label,
                activation: src.activation,
                tracks: src.tracks.map(\.djSourceTrack)
            )
        }

        let planResponse: DjRouteResponse
        do {
            if mediaAccess == nil {
                mediaAccess = try await client.mediaAccess()
                offline.updateMediaAccess(mediaAccess)
            }
            planResponse = try await client.djWork.plan(
                sources: wireSources,
                sourcePolicy: "explicit",
                limit: 8,
                segmentIndex: 0,
                using: station
            )
        } catch {
            failDjStart(error)
            throw error
        }
        guard djSession.isActive, djSession.sources.contains(where: { $0.id == source.id }) else {
            return
        }

        let collectionMap = collection
        let openingItem = planResponse.opening?.playbackItem(collection: collectionMap) ?? playable.first
        let routeItems: [DjRouteEntry] = planResponse.items.compactMap { item in
            guard let routeItem = item.playbackItem(collection: collectionMap) else { return nil }
            let proposal = DjTransitionProposal(
                fromKey: item.recommendationIdentity,
                transition: item.transition
            )
            return DjRouteEntry(
                queueID: item.requestId ?? UUID().uuidString,
                item: routeItem,
                kind: item.routeKind ?? .generated,
                ownerQueueID: nil,
                proposal: proposal,
                fromAnalysis: nil,
                toAnalysis: item.analysis,
                sourceSetLabel: item.sourceSetLabel,
                reason: item.reason
            )
        }

        var occurrences: [QueueOccurrence] = []
        if let opening = openingItem {
            let openQueueID = UUID().uuidString
            let entry = DjRouteEntry(
                queueID: openQueueID,
                item: opening,
                kind: .generated,
                sourceSetLabel: label
            )
            occurrences.append(QueueOccurrence(item: opening, lane: .generated, generatedBy: nil, remoteID: openQueueID, djRouteKind: .generated))
            djSession.route = [entry] + routeItems
            djSession.currentQueueID = openQueueID
        } else {
            djSession.route = routeItems
            djSession.currentQueueID = routeItems.first?.queueID
        }

        for entry in routeItems {
            occurrences.append(
                QueueOccurrence(
                    id: UUID(uuidString: entry.queueID) ?? UUID(),
                    item: entry.item,
                    lane: .generated,
                    generatedBy: nil,
                    remoteID: entry.queueID,
                    djRouteKind: entry.kind,
                    djOwnerQueueID: entry.ownerQueueID
                )
            )
        }

        djSession.phase = planResponse.degraded ? .degraded : (djSession.route.isEmpty ? .exhausted : .ready)
        queue = PlayQueue(occurrences: occurrences, currentIndex: occurrences.isEmpty ? nil : 0, repeatMode: .off)
        startCurrent()
    }

    func startDjFromCurrent() async throws {
        guard let current, let occurrence = queue.currentOccurrence,
              let client, let station = connection else { return }
        cancelDjTasks()
        clearRadio()
        resetAutoplay()
        client.djWork.beginSession()

        var nextState = DjSessionState()
        nextState.isActive = true
        nextState.phase = .starting
        nextState.mixing = djMixingEnabled
        nextState.currentQueueID = occurrence.queueID
        _ = nextState.addSource(label: current.title, tracks: [current])
        djSession = nextState
        djError = nil
        djRefinedTransitionPair = nil

        let wireSources = djSession.sources.map { src in
            DjSourceInput(
                id: src.id,
                label: src.label,
                activation: src.activation,
                tracks: src.tracks.map(\.djSourceTrack)
            )
        }
        let response: DjRouteResponse
        do {
            response = try await client.djWork.plan(
                sources: wireSources,
                seed: current.djSourceTrack,
                heard: djSession.heard.map(\.djSourceTrack),
                sourcePolicy: "explicit",
                limit: 8,
                using: station
            )
        } catch {
            failDjStart(error)
            throw error
        }
        let collection = collectionProvider?()
        let seedEntry = DjRouteEntry(
            queueID: occurrence.queueID,
            item: current,
            kind: .generated,
            sourceSetLabel: current.title
        )
        let planned = response.items.compactMap { item -> DjRouteEntry? in
            guard let routeItem = item.playbackItem(collection: collection) else { return nil }
            return DjRouteEntry(
                queueID: item.requestId ?? UUID().uuidString,
                item: routeItem,
                kind: item.routeKind ?? .generated,
                proposal: DjTransitionProposal(fromKey: current.trackID ?? current.id, transition: item.transition),
                toAnalysis: item.analysis,
                sourceSetLabel: item.sourceSetLabel,
                reason: item.reason
            )
        }
        djSession.route = [seedEntry] + planned
        djSession.phase = response.degraded ? .degraded : (planned.isEmpty ? .exhausted : .ready)
        applyDjRouteToQueue(keepingCurrent: occurrence)
    }

    func stopDj() {
        guard djSession.isActive else { return }
        stopDjSilentlyIfActive()
        publishStateToServer()
    }

    func stopDjSilentlyIfActive() {
        cancelDjTasks()
        guard djSession.isActive else { return }
        djSession = DjSessionState()
        djRefinedTransitionPair = nil
        djError = nil
        if let station = connection, let client {
            Task { await client.djWork.endSession(using: station) }
        }
    }

    func addDjSource(tracks: [PlayableItem], label: String) async throws {
        let playable = tracks.filter(\.isPlayable)
        guard !playable.isEmpty else { return }
        if !djSession.isActive {
            try await startDj(tracks: playable, label: label)
            return
        }
        _ = djSession.addSource(label: label, tracks: playable)
        await replanDjDirection()
    }

    func removeDjSource(id: String) async throws {
        guard djSession.isActive else { return }
        guard djSession.removeSource(id: id) else { return }
        if djSession.sources.isEmpty {
            stopDj()
            return
        }
        await replanDjDirection()
    }

    func changeDjSession(tracks: [PlayableItem], label: String) async throws {
        let playable = tracks.filter(\.isPlayable)
        guard !playable.isEmpty else { return }
        if !djSession.isActive {
            try await startDj(tracks: playable, label: label)
            return
        }
        djSession.sources = []
        _ = djSession.addSource(label: label, tracks: playable)
        await replanDjDirection()
    }

    func placeInDjRoute(tracks: [PlayableItem], beforeQueueID: String?) async throws {
        let playable = tracks.filter(\.isPlayable)
        guard !playable.isEmpty else { return }
        guard djSession.isActive else {
            request(playable[0], playNext: beforeQueueID != nil)
            return
        }
        guard let client, let station = connection else { return }
        let seedItem = djSession.route.last(where: { $0.queueID == djSession.currentQueueID })?.item ?? current
        guard let seedItem else { return }

        let collection = collectionProvider?()
        let requests: [DjPlacementRequestEntry] = playable.map { item in
            DjPlacementRequestEntry(
                track: item.djSourceTrack,
                requestedQueueId: UUID().uuidString,
                beforeQueueId: beforeQueueID
            )
        }
        let placements = try await client.djWork.placeGroup(
            seed: seedItem.djSourceTrack,
            route: djSession.route.map(\.routeOccurrenceInput),
            requests: requests,
            exclude: djSession.heard.map(\.djSourceTrack).map(\.id),
            using: station
        )

        var route = djSession.route
        let floor = djSession.editableFromIndex - 1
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
            let safeIdx = min(max(djSession.editableFromIndex, insertIdx), route.count)
            route.insert(contentsOf: inserted, at: safeIdx)
        }
        djSession.route = route
        applyDjRouteToQueue(keepingCurrent: queue.currentOccurrence)
    }

    @discardableResult
    func promoteDjEntry(queueID: String) -> Bool {
        guard djSession.isActive else { return false }
        let rows = djSession.route.map(\.policyRow)
        let editable = djSession.editableFromIndex
        let beforeKey = djSession.route.indices.contains(editable) ? djSession.route[editable].queueID : nil
        guard let orderedKeys = DjRoutePolicy.moveBefore(
            rows: rows,
            target: queueID,
            before: beforeKey,
            floor: max(-1, editable - 1)
        ) else {
            return false
        }
        let byKey = Dictionary(uniqueKeysWithValues: djSession.route.map { ($0.queueID, $0) })
        djSession.route = orderedKeys.compactMap { byKey[$0] }
        applyDjRouteToQueue(keepingCurrent: queue.currentOccurrence)
        return true
    }

    @discardableResult
    func avoidDjEntry(queueID: String) async -> Bool {
        guard djSession.isActive else { return false }
        let rows = djSession.route.map(\.policyRow)
        let removedKeys = Set(DjRoutePolicy.removed(rows: rows, target: queueID))
        guard !removedKeys.isEmpty else { return false }
        let protected = djSession.protectedKeys
        guard removedKeys.isDisjoint(with: protected) else { return false }
        djSession.route.removeAll { removedKeys.contains($0.queueID) }
        applyDjRouteToQueue(keepingCurrent: queue.currentOccurrence)
        await repairDjRoute()
        return true
    }

    /// A plan that failed leaves the booth with the reason and a retry path
    /// (`repairDjRoute` re-plans while the route is empty), never in `starting`.
    func failDjStart(_ error: Error) {
        guard !(error is CancellationError), djSession.isActive else { return }
        Log.dj.error("DJ plan failed: \(error.localizedDescription, privacy: .public)")
        djError = error.localizedDescription
        djSession.phase = .degraded
    }

    func repairDjRoute() async {
        if djSession.isActive, djSession.route.isEmpty {
            djError = nil
            await replanDjDirection()
            return
        }
        guard djSession.isActive, !djSession.repairInFlight,
              let client, let station = connection,
              let seed = current else { return }
        djSession.repairInFlight = true
        defer { djSession.repairInFlight = false }
        djSession.phase = .repairing

        let editable = min(djSession.editableFromIndex, djSession.route.count)
        let lockedPrefix = Array(djSession.route.prefix(editable))
        let futureSlice = Array(djSession.route.dropFirst(editable))
        let exclude = Set(djSession.heard.compactMap { $0.trackID ?? $0.id } + lockedPrefix.compactMap { $0.item.trackID ?? $0.item.id })
        let anchorItem = lockedPrefix.last?.item ?? seed

        do {
            let response = try await client.djWork.repair(
                seed: anchorItem.djSourceTrack,
                route: futureSlice.map(\.routeOccurrenceInput),
                exclude: Array(exclude),
                limit: 8,
                using: station
            )
            let collection = collectionProvider?()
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
            djSession.route = lockedPrefix + repairedTail
            djSession.phase = response.degraded ? .degraded : (repairedTail.isEmpty ? .exhausted : .ready)
            applyDjRouteToQueue(keepingCurrent: queue.currentOccurrence)
        } catch {
            Log.dj.error("DJ route repair failed: \(error.localizedDescription, privacy: .public)")
            djError = error.localizedDescription
            djSession.phase = .degraded
        }
    }

    func setDjMixing(_ enabled: Bool) {
        djMixingEnabled = enabled
        djSession.mixing = enabled
        if let client, let station = connection {
            Task { try? await client.setDjMixing(enabled, using: station) }
        }
        publishStateToServer()
    }

    func syncServerDjMixing(_ enabled: Bool) {
        djMixingEnabled = enabled
        if djSession.isActive {
            djSession.mixing = enabled
        }
    }

    // MARK: - Execution & Seam Refinement

    func syncDjWorkRunway() {
        guard djSession.isActive, let client, let station = connection else { return }
        let future = djSession.route.dropFirst(max(0, djSession.currentIndex + 1)).prefix(5).map(\.item.djSourceTrack)
        guard !future.isEmpty else { return }
        let revision = djSession.revision
        djTasks["work"]?.cancel()
        djTasks["work"] = Task {
            try? await client.djWork.syncWork(tracks: Array(future), revision: revision, using: station)
        }
    }

    func refineUpcomingTransitionIfNeeded() {
        guard djSession.isActive,
              let outgoingOcc = queue.currentOccurrence,
              let incomingOcc = queue.nextOccurrence,
              let client, let station = connection else { return }
        let pairKey = "\(outgoingOcc.queueID)->\(incomingOcc.queueID)"
        guard djRefinedTransitionPair != pairKey else { return }
        djRefinedTransitionPair = pairKey

        let outgoingKey = outgoingOcc.item.trackID ?? outgoingOcc.item.itemID ?? outgoingOcc.item.id
        djTasks["transition"]?.cancel()
        djTasks["transition"] = Task { [weak self] in
            do {
                let response = try await client.djWork.transition(
                    from: outgoingOcc.item.djSourceTrack,
                    to: incomingOcc.item.djSourceTrack,
                    using: station
                )
                guard let self, !Task.isCancelled, self.djSession.isActive,
                      self.queue.currentOccurrence?.id == outgoingOcc.id,
                      let idx = self.djSession.route.firstIndex(where: { $0.queueID == incomingOcc.queueID }) else {
                    return
                }
                self.djSession.route[idx].proposal = DjTransitionProposal(
                    fromKey: outgoingKey,
                    transition: response.transition
                )
                self.djSession.route[idx].fromAnalysis = response.analysis.from
                self.djSession.route[idx].toAnalysis = response.analysis.to
            } catch {
                Log.dj.debug("DJ transition refinement failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func triggerDjMixIfNeeded(at positionSec: Double) {
        guard djSession.isActive,
              !isCrossfading, !decks.isFading, isPlaying, repeatMode != .one,
              let outgoingOcc = queue.currentOccurrence,
              let incomingOcc = queue.nextOccurrence,
              incomingOcc.item.kind != "podcast_episode",
              let duration = durationSec, duration > 4.0 else {
            return
        }
        let outgoingKey = outgoingOcc.item.trackID ?? outgoingOcc.item.itemID ?? outgoingOcc.item.id
        let entry = djSession.route.first { $0.queueID == incomingOcc.queueID }
        guard let resolved = DjPlanPolicy.resolve(
            fromKey: outgoingKey,
            durationSec: duration,
            proposal: entry?.proposal,
            mixing: djSession.mixing
        ) else {
            return
        }

        djSession.transitionTargetQueueID = incomingOcc.queueID
        djSession.transitionAtSec = resolved.outCueSec

        if djSession.mixing && resolved.outRate != 1.0 && positionSec >= resolved.rampStartSec {
            let ramped = Float(resolved.outRate * Double(preferences.musicSpeed))
            decks.setPlaybackRate(ramped, isPodcast: false)
        }

        guard positionSec >= resolved.outCueSec else { return }
        guard resolved.overlapSec > 0 else {
            // Direct cut: let AVPlayer finish outgoing track naturally and advance in `onPlaybackEnded`.
            return
        }
        guard let asset = asset(for: incomingOcc.item) else { return }

        isCrossfading = true
        pendingCrossfade = incomingOcc.id
        crossfadeOutgoingEnded = false
        djSession.transitionPhase = .mixing
        let run = listeningRun(for: incomingOcc, asset: asset)
        if let run { listeningRuns[run.id] = run }
        let gain = loudnessLinearGain(for: incomingOcc.item)
        decks.djMix(
            to: asset,
            plan: resolved,
            listeningID: run?.id,
            incomingLoudnessLinearGain: gain
        )
    }

    // MARK: - Helpers

    func replanDjDirection() async {
        guard djSession.isActive, !djSession.pendingDirection,
              let client, let station = connection else { return }
        djSession.pendingDirection = true
        defer { djSession.pendingDirection = false }

        let anchor = current
        let wireSources = djSession.sources.map { src in
            DjSourceInput(id: src.id, label: src.label, activation: src.activation, tracks: src.tracks.map(\.djSourceTrack))
        }
        do {
            let response = try await client.djWork.plan(
                sources: wireSources,
                seed: anchor?.djSourceTrack,
                heard: djSession.heard.map(\.djSourceTrack),
                sourcePolicy: "explicit",
                limit: 8,
                using: station
            )
            let collection = collectionProvider?()
            let editable = min(djSession.editableFromIndex, djSession.route.count)
            let locked = Array(djSession.route.prefix(editable))
            let previousFuture = Array(djSession.route.dropFirst(editable))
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
                djSession.route = locked + mergedKeys.compactMap { byKey[$0] }
            } else {
                djSession.route = locked + newEntries
            }
            djSession.phase = response.degraded ? .degraded : (djSession.route.isEmpty ? .exhausted : .ready)
            applyDjRouteToQueue(keepingCurrent: queue.currentOccurrence)
        } catch {
            Log.dj.error("DJ direction replan failed: \(error.localizedDescription, privacy: .public)")
            djError = error.localizedDescription
        }
    }

    func applyDjRouteToQueue(keepingCurrent: QueueOccurrence?) {
        let currentKey = keepingCurrent?.queueID ?? djSession.currentQueueID
        var newOccurrences: [QueueOccurrence] = []
        var newIndex: Int?
        for (idx, entry) in djSession.route.enumerated() {
            let uuid = UUID(uuidString: entry.queueID) ?? UUID()
            let occ = QueueOccurrence(
                id: uuid,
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
        queue = PlayQueue(occurrences: newOccurrences, currentIndex: newIndex, repeatMode: .off)
        preloadUpNext()
        syncDjWorkRunway()
        refineUpcomingTransitionIfNeeded()
        publishStateToServer()
    }

    func syncDjRouteFromQueue() {
        guard djSession.isActive else { return }
        if let qid = queue.currentOccurrence?.queueID {
            djSession.currentQueueID = qid
        }
    }

    func restoreDjSession(from imported: ImportedPlaybackSession) {
        var restored = DjSessionState()
        restored.isActive = true
        restored.phase = .ready
        restored.mixing = djMixingEnabled
        restored.currentQueueID = queue.currentOccurrence?.queueID
        restored.restoreWorkspace(imported.autoWorkspace, collection: collectionProvider?())
        restored.route = queue.entries.map { occ in
            DjRouteEntry(
                queueID: occ.queueID,
                item: occ.item,
                kind: occ.djRouteKind ?? (occ.lane == .manual ? .user : .generated),
                ownerQueueID: occ.djOwnerQueueID
            )
        }
        djSession = restored
    }

    func cancelDjTasks() {
        for (_, task) in djTasks {
            task.cancel()
        }
        djTasks.removeAll()
    }
}
