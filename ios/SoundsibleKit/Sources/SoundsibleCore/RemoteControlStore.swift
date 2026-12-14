import Foundation
import SoundsibleContract

public enum RemoteTarget: Equatable, Hashable, Sendable {
    case local
    case remote(String)

    public var remoteDeviceID: String? {
        if case let .remote(id) = self { return id }
        return nil
    }
}

public struct ResumeBannerCandidate: Equatable, Sendable {
    public let deviceID: String
    public let deviceName: String
    public let deviceType: DeviceType
    public let formFactor: FormFactor?
    public let trackTitle: String
    public let artist: String
    public let trackID: String
    public let positionSec: Double
    public let isPlaying: Bool

    public var dismissKey: String { "\(deviceID):\(trackID)" }

    public init(
        deviceID: String,
        deviceName: String,
        deviceType: DeviceType,
        formFactor: FormFactor?,
        trackTitle: String,
        artist: String,
        trackID: String,
        positionSec: Double,
        isPlaying: Bool
    ) {
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.deviceType = deviceType
        self.formFactor = formFactor
        self.trackTitle = trackTitle
        self.artist = artist
        self.trackID = trackID
        self.positionSec = positionSec
        self.isPlaying = isPlaying
    }
}

/// Pure value state machine for Connect / multi-device remote control.
public struct RemoteControlStore: Equatable, Sendable {
    public var target: RemoteTarget = .local
    public private(set) var devices: [Device] = []
    public private(set) var watchedState: DeviceState?
    public private(set) var serverClockOffsetMs: Double = 0
    public private(set) var pendingRev: Int?
    public private(set) var pendingRevDeadline: TimeInterval?
    public private(set) var resumeBannerDismissedKey: String?

    public init() {}

    public mutating func selectLocal() {
        target = .local
        watchedState = nil
        clearPendingRev()
    }

    public mutating func selectRemote(_ deviceID: String) {
        if target != .remote(deviceID) {
            watchedState = nil
            clearPendingRev()
        }
        target = .remote(deviceID)
    }

    public var targetDevice: Device? {
        guard case let .remote(id) = target else { return nil }
        return devices.first { $0.deviceId == id }
    }

    public mutating func applyDeviceList(_ list: [Device], serverNowMs: Int, localNowMs: Double) {
        devices = list
        updateClockOffset(serverNowMs: serverNowMs, localNowMs: localNowMs)
        pruneStaleWatchedStateIfEnded()
    }

    public mutating func applyDeviceUpdated(_ updated: DeviceUpdated, localNowMs: Double) {
        updateClockOffset(serverNowMs: updated.serverNowMs, localNowMs: localNowMs)
        if let idx = devices.firstIndex(where: { $0.deviceId == updated.device.deviceId }) {
            let existing = devices[idx]
            let incomingRev = updated.device.playing?.rev ?? -1
            let existingRev = existing.playing?.rev ?? -1
            // Never regress when an older row with active playing state arrives out of order.
            if existing.playing != nil, updated.device.playing != nil, incomingRev < existingRev {
                return
            }
            devices[idx] = updated.device
        } else {
            devices.append(updated.device)
        }
        if case let .remote(id) = target, updated.device.deviceId == id, updated.device.playing == nil {
            if let existing = watchedState, existing.deviceId == id {
                watchedState = DeviceState(
                    deviceId: existing.deviceId,
                    rev: existing.rev,
                    trackId: nil,
                    track: nil,
                    positionSec: 0,
                    isPlaying: false,
                    measuredAtMs: nil,
                    live: existing.live,
                    session: nil,
                    serverNowMs: updated.serverNowMs
                )
            }
        }
    }

    public mutating func applyWatchSnapshot(
        device: Device?,
        state: PlaybackPublication?,
        serverNowMs: Int,
        localNowMs: Double
    ) {
        let converted = state.map { pub in
            DeviceState(
                deviceId: pub.deviceId,
                rev: pub.rev,
                trackId: pub.trackId,
                track: pub.track,
                positionSec: pub.positionSec,
                isPlaying: pub.isPlaying,
                measuredAtMs: pub.measuredAtMs,
                live: pub.live,
                session: pub.session,
                serverNowMs: serverNowMs
            )
        }
        applyWatchSnapshot(device: device, state: converted, serverNowMs: serverNowMs, localNowMs: localNowMs)
    }

    public mutating func applyWatchSnapshot(
        device: Device?,
        state: DeviceState?,
        serverNowMs: Int,
        localNowMs: Double
    ) {
        updateClockOffset(serverNowMs: serverNowMs, localNowMs: localNowMs)
        if let device {
            if let idx = devices.firstIndex(where: { $0.deviceId == device.deviceId }) {
                devices[idx] = device
            } else {
                devices.append(device)
            }
        }
        guard let state else {
            if let device, case let .remote(id) = target, device.deviceId == id {
                watchedState = nil
            }
            return
        }
        applyDeviceState(state, localNowMs: localNowMs)
    }

    @discardableResult
    public mutating func applyDeviceState(_ incoming: DeviceState, localNowMs: Double) -> Bool {
        updateClockOffset(serverNowMs: incoming.serverNowMs, localNowMs: localNowMs)
        guard case let .remote(id) = target, incoming.deviceId == id else { return false }

        let nowSec = localNowMs / 1000.0
        if let deadline = pendingRevDeadline, nowSec >= deadline {
            clearPendingRev()
        }
        if let current = watchedState, incoming.rev <= current.rev {
            return false
        }
        if let pendingRev, incoming.rev < pendingRev {
            return false
        }
        if let pendingRev, incoming.rev >= pendingRev {
            clearPendingRev()
        }

        var merged = incoming
        if merged.session == nil {
            if merged.track == nil && merged.trackId == nil {
                merged.session = nil
            } else {
                merged.session = watchedState?.session
            }
        }
        watchedState = merged
        return true
    }

    public mutating func markPendingCommandRev(_ rev: Int?, now: TimeInterval) {
        guard let rev else { return }
        if let current = pendingRev {
            pendingRev = max(current, rev)
        } else {
            pendingRev = rev
        }
        pendingRevDeadline = now + 3.0
    }

    public mutating func clearPendingRev() {
        pendingRev = nil
        pendingRevDeadline = nil
    }

    public func interpolatedPositionSec(localNowMs: Double) -> Double {
        guard let state = watchedState else { return 0 }
        let base = max(0, state.positionSec)
        let duration = liveDurationSec(from: state)
        guard state.isPlaying, let measuredAtMs = state.measuredAtMs else {
            return clampDuration(base, duration: duration)
        }
        let elapsedSec = max(0, (localNowMs + serverClockOffsetMs - Double(measuredAtMs)) / 1000.0)
        return clampDuration(base + elapsedSec, duration: duration)
    }

    public func resumeCandidate(ownDeviceID: String?, localHasPlayback: Bool) -> ResumeBannerCandidate? {
        guard !localHasPlayback, target == .local else { return nil }
        let candidates = devices.filter { device in
            guard device.deviceId != ownDeviceID,
                  device.online || device.socketActive,
                  let playing = device.playing else { return false }
            let key = "\(device.deviceId):\(playing.track.id)"
            return key != resumeBannerDismissedKey
        }
        guard let picked = candidates.sorted(by: { lhs, rhs in
            let lPlaying = lhs.playing?.isPlaying == true
            let rPlaying = rhs.playing?.isPlaying == true
            if lPlaying != rPlaying { return lPlaying }
            return (lhs.playing?.rev ?? 0) > (rhs.playing?.rev ?? 0)
        }).first, let playing = picked.playing else { return nil }

        return ResumeBannerCandidate(
            deviceID: picked.deviceId,
            deviceName: picked.deviceName,
            deviceType: picked.deviceType,
            formFactor: picked.formFactor,
            trackTitle: playing.track.title ?? "",
            artist: playing.track.artist ?? "",
            trackID: playing.track.id,
            positionSec: playing.positionSec,
            isPlaying: playing.isPlaying
        )
    }

    public mutating func dismissResumeBanner(for candidate: ResumeBannerCandidate) {
        resumeBannerDismissedKey = candidate.dismissKey
    }

    // MARK: - Helpers

    private mutating func updateClockOffset(serverNowMs: Int, localNowMs: Double) {
        guard serverNowMs > 0 else { return }
        serverClockOffsetMs = Double(serverNowMs) - localNowMs
    }

    private mutating func pruneStaleWatchedStateIfEnded() {
        guard case let .remote(id) = target,
              let device = devices.first(where: { $0.deviceId == id }),
              device.playing == nil,
              var current = watchedState else { return }
        if current.track != nil || current.trackId != nil {
            current.track = nil
            current.trackId = nil
            current.session = nil
            current.isPlaying = false
            watchedState = current
        }
    }

    private func liveDurationSec(from state: DeviceState) -> Double? {
        if case let .number(duration)? = state.live?["duration"], duration.isFinite, duration > 0 {
            return duration
        }
        return state.track?.duration
    }

    private func clampDuration(_ value: Double, duration: Double?) -> Double {
        guard let duration, duration > 0 else { return max(0, value) }
        return min(max(0, value), duration)
    }
}
