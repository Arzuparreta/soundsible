import Foundation
import SoundsibleContract
import SoundsibleCore

/// This device as the station sees it: its registration, the playback state
/// it publishes, and the commands other devices send to it.
@MainActor
final class DevicePresence: PlaybackCollaborator {
    weak var playerRef: PlaybackController?

    /// Changes with each station, so stale commands and publications are refused.
    private(set) var instanceID = UUID().uuidString
    private var publicationSeq = 0
    private var publicationTail: Task<Int?, Error>?
    private var statePublishTask: Task<Void, Never>?
    private var lastStatePublish: ContinuousClock.Instant?

    func resetForStation() {
        instanceID = UUID().uuidString
        publicationSeq = 0
        publicationTail = nil
    }

    func announce() {
        let player = self.player
        if let socket = player.socket, player.remote.isEnabled {
            socket.register(includeRemoteCommands: true)
            return
        }
        guard let client = player.client else { return }
        let registration = DeviceRegistration(deviceID: DeviceIdentity.id, deviceName: DeviceIdentity.name)
        Task {
            try? await client.registerDevice(registration)
        }
    }

    // MARK: - Publication

    func cancelPendingPublish() {
        statePublishTask?.cancel()
    }

    /// Publishes again while playing when the last state is 15 seconds old.
    func publishIfStale() {
        guard let last = lastStatePublish, last.duration(to: .now) >= .seconds(15) else { return }
        publishState()
    }

    func publishState() {
        let player = self.player
        guard player.client != nil, player.current != nil || player.socket != nil else { return }
        lastStatePublish = .now
        statePublishTask?.cancel()
        statePublishTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(200))
                _ = try await self?.publishNow()
            } catch is CancellationError {
                return
            } catch {
                Log.remote.debug("Playback state update failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func exportSession() -> [String: JSONValue]? {
        let player = self.player
        return player.queue.exportSession(
            positionSec: player.positionSec,
            isPlaying: player.isPlaying,
            mode: player.dj.isActive ? "auto" : "now_playing",
            radioSeed: player.radio.seed.map(PlayQueue.wireTrack(for:)),
            autoWorkspace: player.dj.isActive ? player.dj.session.exportWorkspace() : nil
        )
    }

    private func publishNow() async throws -> Int? {
        let player = self.player
        guard let client = player.client, let connection = player.connection else { return nil }
        publicationSeq += 1
        let current = player.current
        let trackID = current.map { $0.trackID ?? $0.itemID ?? $0.id }
        let track = current.map(PlayQueue.wireTrack(for:))
        var live: [String: JSONValue] = [
            "phase": .string(current == nil ? "idle" : player.isPlaying ? "playing" : "paused"),
        ]
        if let durationSec = player.durationSec, durationSec.isFinite {
            live["duration"] = .number(durationSec)
        }
        if player.dj.isActive {
            live["dj"] = .object(player.dj.session.liveDictionary())
        }
        let sessionPayload = exportSession()
        let state = RemotePlaybackState(
            trackID: trackID,
            positionSec: player.positionSec,
            isPlaying: player.isPlaying,
            deviceID: DeviceIdentity.id,
            instanceID: instanceID,
            sequence: publicationSeq,
            track: track,
            live: live,
            session: sessionPayload?["session"].flatMap { val in
                if case let .object(obj) = val { return obj }
                return nil
            }
        )
        let previous = publicationTail
        let instanceID = self.instanceID
        let publication = Task { [weak self] () throws -> Int? in
            _ = await previous?.result
            guard let self, let player = self.playerRef,
                  player.connection == connection, self.instanceID == instanceID else { return nil }
            return try await client.publishPlaybackState(state, using: connection).rev
        }
        publicationTail = publication
        return try await publication.value
    }

    // MARK: - Incoming Commands

    func execute(_ event: DeviceCommand, instanceID: String) async -> StationSocket.CommandAck {
        let player = self.player
        guard self.instanceID == instanceID, player.remote.isEnabled else { return .rejected(reason: "invalid_state") }
        guard RemoteCommand.supportedIOSNames.contains(event.name) else { return .rejected(reason: "unsupported") }
        guard let command = RemoteCommand(event) else { return .rejected(reason: "invalid") }

        let collection = player.collection
        var exportedState: [String: JSONValue]?

        switch command {
        case .play:
            guard player.current != nil else { return .rejected(reason: "nothing_playing") }
            if !player.isPlaying { player.resume() }

        case .pause:
            guard player.current != nil else { return .rejected(reason: "nothing_playing") }
            if player.isPlaying || player.driver.isTransitioning { player.pause() }

        case .next:
            guard player.current != nil, player.queue.upNext != nil else { return .rejected(reason: "invalid_state") }
            player.next()

        case .previous:
            guard player.current != nil else { return .rejected(reason: "nothing_playing") }
            player.previous()

        case let .seek(position):
            guard player.current != nil, let durationSec = player.durationSec, durationSec.isFinite else {
                return .rejected(reason: "invalid_state")
            }
            player.seek(to: min(position, durationSec))

        case let .setShuffle(enabled):
            player.setShuffled(enabled)

        case let .setRepeat(mode):
            player.repeatMode = mode

        case let .playTracks(rawTracks, index, context):
            let items = rawTracks.compactMap { PlayableItem.fromWireTrack($0, collection: collection) }
            guard !items.isEmpty else { return .rejected(reason: "invalid") }
            let clamped = min(max(0, index), items.count - 1)
            let title: String? = {
                if case let .string(t)? = context?["title"] { return t }
                return nil
            }()
            do {
                try await player.playCollection(items, startingAt: clamped, title: title)
            } catch {
                return .rejected(reason: "failed")
            }

        case let .queueAdd(rawTrack, position):
            guard let rawItem = PlayableItem.fromWireTrack(rawTrack, collection: collection) else {
                return .rejected(reason: "invalid")
            }
            let item = await player.media.resolve(rawItem)
            if player.dj.isActive {
                let beforeID = position == .next ? player.dj.nextRouteQueueID : nil
                do {
                    try await player.dj.route.place(tracks: [item], beforeQueueID: beforeID)
                } catch {
                    return .rejected(reason: "failed")
                }
            } else {
                player.upcoming.request(item, playNext: position == .next)
            }

        case let .queueMove(queueID, beforeQueueID):
            guard player.current != nil,
                  let moved = player.queue.occurrence(byQueueID: queueID) else {
                return .rejected(reason: "invalid_state")
            }
            let target = beforeQueueID.flatMap { player.queue.occurrence(byQueueID: $0)?.id }
            guard player.upcoming.move(moved.id, before: target) else { return .rejected(reason: "invalid_state") }

        case let .queueRemove(queueID):
            guard let target = player.queue.occurrence(byQueueID: queueID) else { return .rejected(reason: "invalid_state") }
            player.upcoming.remove(target.id)

        case let .queuePlayEntry(queueID):
            guard let target = player.queue.occurrence(byQueueID: queueID) else { return .rejected(reason: "invalid_state") }
            player.upcoming.play(target.id)

        case let .radioStart(rawTrack):
            guard let item = PlayableItem.fromWireTrack(rawTrack, collection: collection) else {
                return .rejected(reason: "invalid")
            }
            do {
                try await player.radio.start(from: item)
            } catch {
                return .rejected(reason: "failed")
            }

        case .radioStop:
            player.radio.stop()

        case let .djStart(rawTracks, label):
            let items = rawTracks.compactMap { PlayableItem.fromWireTrack($0, collection: collection) }
            guard !items.isEmpty else { return .rejected(reason: "invalid") }
            do {
                try await player.dj.start(tracks: items, label: label)
            } catch {
                return .rejected(reason: "failed")
            }

        case .djStartFromCurrent:
            guard player.current != nil else { return .rejected(reason: "nothing_playing") }
            do {
                try await player.dj.startFromCurrent()
            } catch {
                return .rejected(reason: "failed")
            }

        case .djStop:
            player.dj.stop()

        case let .djPlace(rawTracks, beforeQueueID):
            let items = rawTracks.compactMap { PlayableItem.fromWireTrack($0, collection: collection) }
            guard !items.isEmpty else { return .rejected(reason: "invalid") }
            do {
                try await player.dj.route.place(tracks: items, beforeQueueID: beforeQueueID)
            } catch {
                return .rejected(reason: "failed")
            }

        case let .djPromote(queueID):
            guard player.dj.route.promote(queueID: queueID) else { return .rejected(reason: "invalid_state") }

        case let .djAvoid(queueID):
            guard await player.dj.route.avoid(queueID: queueID) else { return .rejected(reason: "invalid_state") }

        case let .djAddSource(rawTracks, label):
            let items = rawTracks.compactMap { PlayableItem.fromWireTrack($0, collection: collection) }
            guard !items.isEmpty else { return .rejected(reason: "invalid") }
            do {
                try await player.dj.addSource(tracks: items, label: label)
            } catch {
                return .rejected(reason: "failed")
            }

        case let .djRemoveSource(sourceID):
            do {
                try await player.dj.removeSource(id: sourceID)
            } catch {
                return .rejected(reason: "failed")
            }

        case let .djChangeSession(rawTracks, label):
            let items = rawTracks.compactMap { PlayableItem.fromWireTrack($0, collection: collection) }
            guard !items.isEmpty else { return .rejected(reason: "invalid") }
            do {
                try await player.dj.changeSession(tracks: items, label: label)
            } catch {
                return .rejected(reason: "failed")
            }

        case .djRepair:
            await player.dj.route.repair()

        case let .djSetMixing(enabled):
            player.dj.setMixing(enabled)

        case .sessionExport:
            guard let exported = exportSession() else {
                return .rejected(reason: "nothing_playing")
            }
            exportedState = exported

        case let .sessionImport(state):
            guard let imported = PlayQueue.importSession(state, collection: collection) else {
                return .rejected(reason: "invalid")
            }
            player.dj.stopSilentlyIfActive()
            player.radio.clear()
            player.autoplay.reset()
            if imported.mode == "radio", let seed = imported.radioSeed,
               let seedItem = PlayableItem.fromWireTrack(seed, collection: collection) {
                player.radio.restore(seed: await player.media.resolve(seedItem))
            }
            let resolvedEntries = await player.media.resolve(imported.queue.entries.map(\.item))
            let rebuiltOccurrences = zip(imported.queue.entries, resolvedEntries).map { occ, item in
                QueueOccurrence(
                    id: occ.id,
                    item: item,
                    lane: occ.lane,
                    generatedBy: occ.generatedBy,
                    remoteID: occ.queueID,
                    djRouteKind: occ.djRouteKind,
                    djOwnerQueueID: occ.djOwnerQueueID
                )
            }
            player.queue = PlayQueue(
                occurrences: rebuiltOccurrences,
                currentIndex: imported.queue.currentIndex,
                repeatMode: imported.queue.repeatMode,
                isShuffled: imported.queue.isShuffled,
                contextTitle: imported.queue.contextTitle
            )
            if imported.mode == "auto" {
                player.dj.restoreSession(from: imported)
            }
            if let client = player.client, player.media.access == nil {
                let access = try? await client.mediaAccess()
                player.media.update(access)
            }
            player.startCurrent(from: imported.positionSec, autoPause: !imported.isPlaying)

        case .sessionRelease:
            player.stop()

        case .setVolume, .setMuted:
            return .rejected(reason: "unsupported")
        }

        cancelPendingPublish()
        do {
            if let revision = try await publishNow(), self.instanceID == instanceID {
                return .applied(rev: revision, state: exportedState)
            }
        } catch {
            Log.remote.error("Remote command state update failed: \(error.localizedDescription, privacy: .public)")
        }
        return .rejected(reason: "invalid_state")
    }
}
