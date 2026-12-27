import Foundation
import SoundsibleContract
import SoundsibleCore

/// Proactive DJ runway refill, fail-to-seed backup continuation, and automatic
/// resume when playback reaches the end of an empty DJ route.
extension DjRouteEditor {
    private static let refillThreshold = 3

    func resetPaging() {
        refillTask?.cancel()
        refillTask = nil
        segmentIndex = 0
    }

    /// Proactively extends the DJ route before the queue runs dry.
    func refillIfNeeded() {
        guard dj.session.isActive, !dj.session.pendingDirection, !dj.session.repairInFlight, refillTask == nil else {
            return
        }
        let upcomingCount = max(0, dj.session.route.count - (dj.session.currentIndex + 1))
        guard upcomingCount <= Self.refillThreshold, let anchor = dj.session.route.last?.item ?? player.current else {
            return
        }
        let epoch = dj.sessionEpoch
        refillTask = Task { [weak self] in
            guard let self else { return }
            defer { self.refillTask = nil }
            await self.appendRunway(from: anchor, epoch: epoch)
        }
    }

    /// Called when the last song in a DJ route finishes playing with nothing queued next.
    func recoverAfterEnded() async {
        guard dj.session.isActive else { return }
        dj.waitingForRoute = true
        await replan()
        resumeIfWaiting()
    }

    /// Fallback continuation when `dj-plan` fails or returns an empty route:
    /// asks the station's general plan command first, then falls back to local collection tracks.
    func recoverBackupEntries(from anchor: PlayableItem, limit: Int = 8) async -> [DjRouteEntry] {
        let player = self.player
        let existingKeys = currentIdentityKeys(including: anchor)
        if let client = player.client, let station = player.connection, let ref = anchor.radioRef {
            let excludeRefs = Array(Set(player.queue.planningExclusions + [ref]).prefix(200))
            if let response = try? await client.sendCommand(
                .plan,
                CommandRequest(ref: ref, intent: .radio, exclude: excludeRefs, limit: limit),
                using: station
            ) {
                let collection = player.collection
                var seen = existingKeys
                let entries: [DjRouteEntry] = (response.plan?.items ?? []).compactMap { item in
                    guard let playable = item.playbackItem(collection: collection), playable.isPlayable,
                          playable.kind != "podcast_episode" else { return nil }
                    let keys = DjBackupRoute.identityKeys(for: playable)
                    guard keys.isDisjoint(with: seen) else { return nil }
                    seen.formUnion(keys)
                    return DjRouteEntry(
                        queueID: UUID().uuidString,
                        item: playable,
                        kind: .generated,
                        sourceSetLabel: anchor.title,
                        reason: item.reason
                    )
                }
                if !entries.isEmpty {
                    return entries
                }
            }
        }
        guard let collection = player.collection else { return [] }
        let backupItems = DjBackupRoute.select(
            seed: anchor,
            collectionTracks: collection.items(in: .allTracks).items,
            favourites: collection.items(in: .favourites).items,
            excluding: existingKeys,
            limit: limit
        )
        return backupItems.map { item in
            DjRouteEntry(
                queueID: UUID().uuidString,
                item: item,
                kind: .generated,
                sourceSetLabel: StationMessages.main("library.songs"),
                reason: nil
            )
        }
    }

    func appendRunway(from anchor: PlayableItem, epoch: Int) async {
        let player = self.player
        guard dj.session.isActive, dj.sessionEpoch == epoch,
              let client = player.client, let station = player.connection else { return }
        segmentIndex += 1
        var appended: [DjRouteEntry] = []
        if let response = try? await client.djWork.plan(
            sources: dj.wireSources,
            seed: anchor.djSourceTrack,
            heard: dj.session.heard.map(\.djSourceTrack),
            sourcePolicy: "explicit",
            exclude: Array(currentIdentityKeys(including: anchor)),
            limit: 8,
            segmentIndex: segmentIndex,
            using: station
        ) {
            guard dj.session.isActive, dj.sessionEpoch == epoch else { return }
            let collection = player.collection
            var seen = currentIdentityKeys(including: anchor)
            appended = response.items.compactMap { item in
                guard let routeItem = item.playbackItem(collection: collection) else { return nil }
                let keys = DjBackupRoute.identityKeys(for: routeItem)
                guard keys.isDisjoint(with: seen) else { return nil }
                seen.formUnion(keys)
                return DjRouteEntry(
                    queueID: item.requestId ?? UUID().uuidString,
                    item: routeItem,
                    kind: item.routeKind ?? .generated,
                    proposal: DjTransitionProposal(fromKey: anchor.trackID ?? anchor.id, transition: item.transition),
                    toAnalysis: item.analysis,
                    sourceSetLabel: item.sourceSetLabel,
                    reason: item.reason
                )
            }
        }
        if appended.isEmpty {
            appended = await recoverBackupEntries(from: anchor, limit: 8)
            guard dj.session.isActive, dj.sessionEpoch == epoch else { return }
        }
        guard !appended.isEmpty else { return }
        dj.lastError = nil
        dj.session.route.append(contentsOf: appended)
        if dj.session.phase == .exhausted || dj.session.phase == .degraded {
            dj.session.phase = .ready
        }
        apply(keepingCurrent: player.queue.currentOccurrence)
        resumeIfWaiting()
    }

    func currentIdentityKeys(including anchor: PlayableItem?) -> Set<String> {
        var keys: Set<String> = []
        for entry in dj.session.route {
            keys.formUnion(DjBackupRoute.identityKeys(for: entry.item))
        }
        for item in dj.session.heard {
            keys.formUnion(DjBackupRoute.identityKeys(for: item))
        }
        if let anchor {
            keys.formUnion(DjBackupRoute.identityKeys(for: anchor))
        }
        return keys
    }

    func resumeIfWaiting() {
        guard dj.waitingForRoute, dj.session.isActive else { return }
        guard player.queue.advanceAfterPlaybackEnded() != nil else { return }
        dj.waitingForRoute = false
        syncFromQueue()
        player.startCurrent()
    }
}
