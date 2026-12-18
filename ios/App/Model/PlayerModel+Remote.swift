import Foundation
import SoundsibleContract
import SoundsibleCore

extension PlayerModel {
    func publishAfterReconnect() {
        publishStateToServer()
    }

    func handleSocketConnected() async {
        guard isRemoteEnabled else { return }
        await refreshRemoteDevices()
        if case let .remote(deviceID) = remoteControl.target, let socket {
            let answer = await socket.watchDevice(deviceID)
            let nowMs = Date().timeIntervalSince1970 * 1000.0
            remoteControl.applyWatchSnapshot(
                device: answer?.device,
                state: answer?.state,
                serverNowMs: answer?.serverNowMs ?? 0,
                localNowMs: nowMs
            )
            syncRemoteDisplayTicker()
        }
    }

    func refreshRemoteDevices() async {
        guard isRemoteEnabled, let client, let station = connection else { return }
        do {
            let snapshot = try await client.playbackDevicesSnapshot(using: station)
            guard connection == station else { return }
            let nowMs = Date().timeIntervalSince1970 * 1000.0
            remoteControl.applyDeviceList(snapshot.devices, serverNowMs: snapshot.serverNowMs, localNowMs: nowMs)
            syncRemoteDisplayTicker()
        } catch {
            Log.remote.debug("Device snapshot refresh failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func handleDeviceUpdated(_ updated: DeviceUpdated) {
        let nowMs = Date().timeIntervalSince1970 * 1000.0
        remoteControl.applyDeviceUpdated(updated, localNowMs: nowMs)
        syncRemoteDisplayTicker()
    }

    func handleDeviceState(_ state: DeviceState) {
        let nowMs = Date().timeIntervalSince1970 * 1000.0
        remoteControl.applyDeviceState(state, localNowMs: nowMs)
        syncRemoteDisplayTicker()
    }

    func selectRemoteTarget(_ target: RemoteTarget) async {
        if let previousID = remoteControl.target.remoteDeviceID, previousID != target.remoteDeviceID {
            socket?.unwatchDevice(previousID)
        }
        switch target {
        case .local:
            remoteControl.selectLocal()
            syncRemoteDisplayTicker()
        case let .remote(deviceID):
            remoteControl.selectRemote(deviceID)
            syncRemoteDisplayTicker()
            if let socket {
                let answer = await socket.watchDevice(deviceID)
                guard remoteControl.target == .remote(deviceID) else { return }
                let nowMs = Date().timeIntervalSince1970 * 1000.0
                remoteControl.applyWatchSnapshot(
                    device: answer?.device,
                    state: answer?.state,
                    serverNowMs: answer?.serverNowMs ?? 0,
                    localNowMs: nowMs
                )
                syncRemoteDisplayTicker()
            }
        }
    }

    var activeResumeCandidate: ResumeBannerCandidate? {
        remoteControl.resumeCandidate(ownDeviceID: DeviceIdentity.id, localHasPlayback: current != nil)
    }

    func dismissResumeBanner(_ candidate: ResumeBannerCandidate) {
        remoteControl.dismissResumeBanner(for: candidate)
    }

    var remotePositionSec: Double {
        let _ = remoteDisplayTick
        return remoteControl.interpolatedPositionSec(localNowMs: Date().timeIntervalSince1970 * 1000.0)
    }

    func syncRemoteDisplayTicker() {
        let shouldTick = remoteControl.target != .local && remoteControl.watchedState?.isPlaying == true
        if shouldTick, remoteTickTask == nil {
            remoteTickTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(500))
                    guard let self, !Task.isCancelled else { return }
                    self.remoteDisplayTick &+= 1
                }
            }
        } else if !shouldTick {
            stopRemoteDisplayTicker()
        }
    }

    func stopRemoteDisplayTicker() {
        remoteTickTask?.cancel()
        remoteTickTask = nil
    }

    @discardableResult
    func sendRemoteCommand(name: String, args: [String: JSONValue] = [:]) async -> Bool {
        guard let deviceID = remoteControl.target.remoteDeviceID,
              let client, let station = connection else { return false }
        do {
            let answer = try await client.sendDeviceCommand(deviceID, name: name, args: args, using: station)
            guard answer.status == .applied else { return false }
            remoteControl.markPendingCommandRev(answer.rev, now: Date().timeIntervalSince1970)
            return true
        } catch {
            Log.remote.error("Remote command \(name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    func transferHere(from sourceDeviceID: String) async {
        guard let client, let station = connection else { return }
        do {
            _ = try await client.transferPlayback(from: sourceDeviceID, to: DeviceIdentity.id, using: station)
            await selectRemoteTarget(.local)
            await refreshRemoteDevices()
        } catch {
            Log.remote.error("Transfer to iPhone failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func transferTo(_ targetDeviceID: String) async {
        guard let client, let station = connection else { return }
        do {
            let answer = try await client.transferPlayback(from: DeviceIdentity.id, to: targetDeviceID, using: station)
            if answer.status == .applied {
                remoteControl.markPendingCommandRev(answer.rev, now: Date().timeIntervalSince1970)
                await selectRemoteTarget(.remote(targetDeviceID))
                await refreshRemoteDevices()
            }
        } catch {
            Log.remote.error("Transfer to remote device failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Publication & Incoming Execution

    func publishStateToServer() {
        guard client != nil, current != nil || socket != nil else { return }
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

    func publishNow() async throws -> Int? {
        guard let client, let connection else { return nil }
        publicationSeq += 1
        let trackID = current.map { $0.trackID ?? $0.itemID ?? $0.id }
        let track = current.map(PlayQueue.wireTrack(for:))
        var live: [String: JSONValue] = [
            "phase": .string(current == nil ? "idle" : isPlaying ? "playing" : "paused"),
        ]
        if let durationSec, durationSec.isFinite {
            live["duration"] = .number(durationSec)
        }
        if djSession.isActive {
            live["dj"] = .object(djSession.liveDictionary())
        }
        let sessionPayload = queue.exportSession(
            positionSec: positionSec,
            isPlaying: isPlaying,
            mode: djSession.isActive ? "auto" : "now_playing",
            radioSeed: radioSeed.map(PlayQueue.wireTrack(for:)),
            autoWorkspace: djSession.isActive ? djSession.exportWorkspace() : nil
        )
        let state = RemotePlaybackState(
            trackID: trackID,
            positionSec: positionSec,
            isPlaying: isPlaying,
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
            guard let self, self.connection == connection, self.instanceID == instanceID else { return nil }
            return try await client.publishPlaybackState(state, using: connection).rev
        }
        publicationTail = publication
        return try await publication.value
    }

    func executeRemote(_ event: DeviceCommand, instanceID: String) async -> StationSocket.CommandAck {
        guard self.instanceID == instanceID, isRemoteEnabled else { return .rejected(reason: "invalid_state") }
        guard RemoteCommand.supportedIOSNames.contains(event.name) else { return .rejected(reason: "unsupported") }
        guard let command = RemoteCommand(event) else { return .rejected(reason: "invalid") }

        let collection = collectionProvider?()
        var exportedState: [String: JSONValue]?

        switch command {
        case .play:
            guard current != nil else { return .rejected(reason: "nothing_playing") }
            if !isPlaying { resume() }

        case .pause:
            guard current != nil else { return .rejected(reason: "nothing_playing") }
            if isPlaying || mediaTransition != nil { pause() }

        case .next:
            guard current != nil, queue.upNext != nil else { return .rejected(reason: "invalid_state") }
            next()

        case .previous:
            guard current != nil else { return .rejected(reason: "nothing_playing") }
            previous()

        case let .seek(position):
            guard current != nil, let durationSec, durationSec.isFinite else { return .rejected(reason: "invalid_state") }
            seek(to: min(position, durationSec))

        case let .setShuffle(enabled):
            setShuffled(enabled)

        case let .setRepeat(mode):
            repeatMode = mode

        case let .playTracks(rawTracks, index, context):
            let items = rawTracks.compactMap { PlayableItem.fromWireTrack($0, collection: collection) }
            guard !items.isEmpty else { return .rejected(reason: "invalid") }
            let clamped = min(max(0, index), items.count - 1)
            let title: String? = {
                if case let .string(t)? = context?["title"] { return t }
                return nil
            }()
            do {
                try await playCollection(items, startingAt: clamped, title: title)
            } catch {
                return .rejected(reason: "failed")
            }

        case let .queueAdd(rawTrack, position):
            guard let rawItem = PlayableItem.fromWireTrack(rawTrack, collection: collection) else {
                return .rejected(reason: "invalid")
            }
            let item = await resolvePlayableItem(rawItem)
            if djSession.isActive {
                let nextIdx = djSession.currentIndex + 1
                let beforeID = position == .next && djSession.route.indices.contains(nextIdx)
                    ? djSession.route[nextIdx].queueID
                    : nil
                do {
                    try await placeInDjRoute(tracks: [item], beforeQueueID: beforeID)
                } catch {
                    return .rejected(reason: "failed")
                }
            } else {
                request(item, playNext: position == .next)
            }

        case let .queueMove(queueID, beforeQueueID):
            guard current != nil,
                  let moved = queue.occurrence(byQueueID: queueID) else {
                return .rejected(reason: "invalid_state")
            }
            let target = beforeQueueID.flatMap { queue.occurrence(byQueueID: $0)?.id }
            guard moveUpcoming(moved.id, before: target) else { return .rejected(reason: "invalid_state") }

        case let .queueRemove(queueID):
            guard let target = queue.occurrence(byQueueID: queueID) else { return .rejected(reason: "invalid_state") }
            removeUpcoming(target.id)

        case let .queuePlayEntry(queueID):
            guard let target = queue.occurrence(byQueueID: queueID) else { return .rejected(reason: "invalid_state") }
            playUpcoming(target.id)

        case let .radioStart(rawTrack):
            guard let item = PlayableItem.fromWireTrack(rawTrack, collection: collection) else {
                return .rejected(reason: "invalid")
            }
            do {
                try await startRadio(from: item)
            } catch {
                return .rejected(reason: "failed")
            }

        case .radioStop:
            stopRadio()

        case let .djStart(rawTracks, label):
            let items = rawTracks.compactMap { PlayableItem.fromWireTrack($0, collection: collection) }
            guard !items.isEmpty else { return .rejected(reason: "invalid") }
            do {
                try await startDj(tracks: items, label: label)
            } catch {
                return .rejected(reason: "failed")
            }

        case .djStartFromCurrent:
            guard current != nil else { return .rejected(reason: "nothing_playing") }
            do {
                try await startDjFromCurrent()
            } catch {
                return .rejected(reason: "failed")
            }

        case .djStop:
            stopDj()

        case let .djPlace(rawTracks, beforeQueueID):
            let items = rawTracks.compactMap { PlayableItem.fromWireTrack($0, collection: collection) }
            guard !items.isEmpty else { return .rejected(reason: "invalid") }
            do {
                try await placeInDjRoute(tracks: items, beforeQueueID: beforeQueueID)
            } catch {
                return .rejected(reason: "failed")
            }

        case let .djPromote(queueID):
            guard promoteDjEntry(queueID: queueID) else { return .rejected(reason: "invalid_state") }

        case let .djAvoid(queueID):
            guard await avoidDjEntry(queueID: queueID) else { return .rejected(reason: "invalid_state") }

        case let .djAddSource(rawTracks, label):
            let items = rawTracks.compactMap { PlayableItem.fromWireTrack($0, collection: collection) }
            guard !items.isEmpty else { return .rejected(reason: "invalid") }
            do {
                try await addDjSource(tracks: items, label: label)
            } catch {
                return .rejected(reason: "failed")
            }

        case let .djRemoveSource(sourceID):
            do {
                try await removeDjSource(id: sourceID)
            } catch {
                return .rejected(reason: "failed")
            }

        case let .djChangeSession(rawTracks, label):
            let items = rawTracks.compactMap { PlayableItem.fromWireTrack($0, collection: collection) }
            guard !items.isEmpty else { return .rejected(reason: "invalid") }
            do {
                try await changeDjSession(tracks: items, label: label)
            } catch {
                return .rejected(reason: "failed")
            }

        case .djRepair:
            await repairDjRoute()

        case let .djSetMixing(enabled):
            setDjMixing(enabled)

        case .sessionExport:
            guard let exported = queue.exportSession(
                positionSec: positionSec,
                isPlaying: isPlaying,
                mode: djSession.isActive ? "auto" : "now_playing",
                radioSeed: radioSeed.map(PlayQueue.wireTrack(for:)),
                autoWorkspace: djSession.isActive ? djSession.exportWorkspace() : nil
            ) else {
                return .rejected(reason: "nothing_playing")
            }
            exportedState = exported

        case let .sessionImport(state):
            guard let imported = PlayQueue.importSession(state, collection: collection) else {
                return .rejected(reason: "invalid")
            }
            stopDjSilentlyIfActive()
            clearRadio()
            resetAutoplay()
            if imported.mode == "radio", let seed = imported.radioSeed,
               let seedItem = PlayableItem.fromWireTrack(seed, collection: collection) {
                radioSeed = await resolvePlayableItem(seedItem)
            }
            let resolvedEntries = await resolvePlayableItems(imported.queue.entries.map(\.item))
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
            queue = PlayQueue(
                occurrences: rebuiltOccurrences,
                currentIndex: imported.queue.currentIndex,
                repeatMode: imported.queue.repeatMode,
                isShuffled: imported.queue.isShuffled,
                contextTitle: imported.queue.contextTitle
            )
            if imported.mode == "auto" {
                restoreDjSession(from: imported)
            }
            if let client, mediaAccess == nil {
                mediaAccess = try? await client.mediaAccess()
                offline.updateMediaAccess(mediaAccess)
            }
            startCurrent(from: imported.positionSec, autoPause: !imported.isPlaying)

        case .sessionRelease:
            stop()

        case .setVolume, .setMuted:
            return .rejected(reason: "unsupported")
        }

        statePublishTask?.cancel()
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
