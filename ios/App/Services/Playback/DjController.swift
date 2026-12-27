import Foundation
import SoundsibleContract
import SoundsibleCore

/// DJ mode: plans a route from the listener's sources, keeps it repaired and
/// refined while it plays, and mixes each seam through the crossfader.
@MainActor
@Observable
final class DjController: PlaybackCollaborator {
    @ObservationIgnored weak var playerRef: PlaybackController?

    var session = DjSessionState()
    var lastError: String?
    private(set) var mixingEnabled = true
    private(set) var sessionEpoch = 0
    /// Playback ended at the end of the route while a refill was in flight;
    /// `route.apply` starts the first new entry as soon as it arrives.
    @ObservationIgnored var waiting = false
    let route = DjRouteEditor()
    let seams = DjSeams()

    var isActive: Bool { session.isActive }

    /// The route entry after the current one, where "play next" lands.
    var nextRouteQueueID: String? {
        let nextIdx = session.currentIndex + 1
        return session.route.indices.contains(nextIdx) ? session.route[nextIdx].queueID : nil
    }

    struct PendingStartFromCurrent {
        let epoch: Int
        let occurrence: QueueOccurrence
        let current: PlayableItem
        let seedEntry: DjRouteEntry
    }

    // MARK: - Session Lifecycle

    func start(tracks: [PlayableItem], label: String) async throws {
        let player = self.player
        guard let client = player.client, let station = player.connection else { throw SoundsibleError.notConfigured }
        let playable = tracks.filter(\.isPlayable)
        guard !playable.isEmpty else { return }

        seams.cancelTasks()
        route.cancelRefill()
        waiting = false
        player.radio.clear()
        player.autoplay.reset()
        sessionEpoch += 1
        let epoch = sessionEpoch
        client.djWork.beginSession()

        var nextState = DjSessionState()
        nextState.isActive = true
        nextState.phase = .starting
        nextState.mixing = mixingEnabled
        nextState.currentQueueID = nil
        let source = nextState.addSource(label: label, tracks: playable)
        session = nextState
        lastError = nil
        seams.forgetRefinedTransition()

        let collection = player.collection
        let sources = wireSources
        let planResponse: DjRouteResponse
        do {
            if player.media.access == nil {
                let access = try await client.mediaAccess()
                player.media.update(access)
            }
            planResponse = try await client.djWork.plan(
                sources: sources,
                sourcePolicy: "explicit",
                limit: 8,
                segmentIndex: 0,
                using: station
            )
        } catch {
            failStart(error, epoch: epoch)
            throw error
        }
        guard session.isActive, sessionEpoch == epoch, session.sources.contains(where: { $0.id == source.id }) else {
            return
        }

        let openingItem = planResponse.opening?.playbackItem(collection: collection) ?? playable.first
        let routeItems: [DjRouteEntry] = planResponse.items.compactMap { item in
            guard let routeItem = item.playbackItem(collection: collection) else { return nil }
            return DjRouteEntry(
                queueID: item.requestId ?? UUID().uuidString,
                item: routeItem,
                kind: item.routeKind ?? .generated,
                ownerQueueID: nil,
                proposal: DjTransitionProposal(fromKey: item.recommendationIdentity, transition: item.transition),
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
            session.route = [entry] + routeItems
            session.currentQueueID = openQueueID
        } else {
            session.route = routeItems
            session.currentQueueID = routeItems.first?.queueID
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

        session.phase = planResponse.degraded ? .degraded : (session.route.isEmpty ? .exhausted : .ready)
        player.queue = PlayQueue(occurrences: occurrences, currentIndex: occurrences.isEmpty ? nil : 0, repeatMode: .off)
        player.startCurrent()
    }

    // Flips DJ state synchronously so the player UI switches on tap without waiting for the network plan.
    func beginStartingFromCurrent() -> PendingStartFromCurrent? {
        let player = self.player
        guard let current = player.current, let occurrence = player.queue.currentOccurrence,
              let client = player.client, player.connection != nil else { return nil }
        seams.cancelTasks()
        route.cancelRefill()
        waiting = false
        player.radio.clear()
        player.autoplay.reset()
        sessionEpoch += 1
        let epoch = sessionEpoch
        client.djWork.beginSession()

        let seedEntry = DjRouteEntry(
            queueID: occurrence.queueID,
            item: current,
            kind: .generated,
            sourceSetLabel: current.title
        )
        var nextState = DjSessionState()
        nextState.isActive = true
        nextState.phase = .starting
        nextState.mixing = mixingEnabled
        nextState.currentQueueID = occurrence.queueID
        nextState.route = [seedEntry]
        _ = nextState.addSource(label: current.title, tracks: [current])
        session = nextState
        lastError = nil
        seams.forgetRefinedTransition()
        return PendingStartFromCurrent(epoch: epoch, occurrence: occurrence, current: current, seedEntry: seedEntry)
    }

    func finishStartingFromCurrent(_ pending: PendingStartFromCurrent) async throws {
        let player = self.player
        guard let client = player.client, let station = player.connection else { return }
        let response: DjRouteResponse
        do {
            response = try await client.djWork.plan(
                sources: wireSources,
                seed: pending.current.djSourceTrack,
                heard: session.heard.map(\.djSourceTrack),
                sourcePolicy: "explicit",
                limit: 8,
                using: station
            )
        } catch {
            failStart(error, epoch: pending.epoch)
            throw error
        }
        guard session.isActive, sessionEpoch == pending.epoch,
              player.queue.currentOccurrence?.id == pending.occurrence.id else {
            return
        }
        let collection = player.collection
        let planned = response.items.compactMap { item -> DjRouteEntry? in
            guard let routeItem = item.playbackItem(collection: collection) else { return nil }
            return DjRouteEntry(
                queueID: item.requestId ?? UUID().uuidString,
                item: routeItem,
                kind: item.routeKind ?? .generated,
                proposal: DjTransitionProposal(fromKey: pending.current.trackID ?? pending.current.id, transition: item.transition),
                toAnalysis: item.analysis,
                sourceSetLabel: item.sourceSetLabel,
                reason: item.reason
            )
        }
        session.route = [pending.seedEntry] + planned
        session.phase = response.degraded ? .degraded : (planned.isEmpty ? .exhausted : .ready)
        route.apply(keepingCurrent: pending.occurrence)
    }

    func startFromCurrent() async throws {
        guard let pending = beginStartingFromCurrent() else { return }
        try await finishStartingFromCurrent(pending)
    }

    func stop() {
        guard session.isActive else { return }
        stopSilentlyIfActive()
        player.presence.publishState()
    }

    func stopSilentlyIfActive() {
        seams.cancelTasks()
        route.cancelRefill()
        waiting = false
        sessionEpoch += 1
        guard session.isActive else { return }
        session = DjSessionState()
        seams.forgetRefinedTransition()
        lastError = nil
        if let station = player.connection, let client = player.client {
            Task { await client.djWork.endSession(using: station) }
        }
    }

    /// Forgets the session without telling the station, for a detached player.
    func reset() {
        seams.cancelTasks()
        route.cancelRefill()
        waiting = false
        sessionEpoch += 1
        session = DjSessionState()
        seams.forgetRefinedTransition()
    }

    func addSource(tracks: [PlayableItem], label: String) async throws {
        let playable = tracks.filter(\.isPlayable)
        guard !playable.isEmpty else { return }
        if !session.isActive {
            try await start(tracks: playable, label: label)
            return
        }
        _ = session.addSource(label: label, tracks: playable)
        await route.replan()
    }

    func removeSource(id: String) async throws {
        guard session.isActive else { return }
        guard session.removeSource(id: id) else { return }
        if session.sources.isEmpty {
            stop()
            return
        }
        await route.replan()
    }

    func changeSession(tracks: [PlayableItem], label: String) async throws {
        let playable = tracks.filter(\.isPlayable)
        guard !playable.isEmpty else { return }
        if !session.isActive {
            try await start(tracks: playable, label: label)
            return
        }
        session.sources = []
        _ = session.addSource(label: label, tracks: playable)
        await route.replan()
    }

    /// A plan that failed leaves the booth with the reason and a retry path
    /// (`route.repair()` re-plans while the route is empty), never in `starting`.
    private func failStart(_ error: Error, epoch: Int) {
        guard !(error is CancellationError), session.isActive, sessionEpoch == epoch else { return }
        Log.dj.error("DJ plan failed: \(error.localizedDescription, privacy: .public)")
        lastError = error.localizedDescription
        session.phase = .degraded
    }

    func setMixing(_ enabled: Bool) {
        mixingEnabled = enabled
        session.mixing = enabled
        if let client = player.client, let station = player.connection {
            Task { try? await client.setDjMixing(enabled, using: station) }
        }
        player.presence.publishState()
    }

    func syncServerMixing(_ enabled: Bool) {
        mixingEnabled = enabled
        if session.isActive {
            session.mixing = enabled
        }
    }

    // MARK: - Route & Queue

    var wireSources: [DjSourceInput] {
        session.sources.map { src in
            DjSourceInput(id: src.id, label: src.label, activation: src.activation, tracks: src.tracks.map(\.djSourceTrack))
        }
    }

    func restoreSession(from imported: ImportedPlaybackSession) {
        let player = self.player
        var restored = DjSessionState()
        restored.isActive = true
        restored.phase = .ready
        restored.mixing = mixingEnabled
        restored.currentQueueID = player.queue.currentOccurrence?.queueID
        restored.restoreWorkspace(imported.autoWorkspace, collection: player.collection)
        restored.route = player.queue.entries.map { occ in
            DjRouteEntry(
                queueID: occ.queueID,
                item: occ.item,
                kind: occ.djRouteKind ?? (occ.lane == .manual ? .user : .generated),
                ownerQueueID: occ.djOwnerQueueID
            )
        }
        session = restored
    }
}
