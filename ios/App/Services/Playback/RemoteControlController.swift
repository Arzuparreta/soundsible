import Foundation
import SoundsibleContract
import SoundsibleCore

/// Controlling another device's playback: the station's device list, the
/// device being watched, the commands sent to it and transfers to and from it.
@MainActor
@Observable
final class RemoteControlController: PlaybackCollaborator {
    @ObservationIgnored weak var playerRef: PlaybackController?

    private(set) var control = RemoteControlStore()
    private(set) var isEnabled = false
    private var displayTick = 0
    @ObservationIgnored private var tickTask: Task<Void, Never>?

    var isControllingRemote: Bool { control.target != .local }

    var hasRemotePlayback: Bool {
        control.watchedState?.track != nil || control.targetDevice?.playing != nil
    }

    var displayTitle: String {
        control.watchedState?.track?.title
            ?? control.targetDevice?.playing?.track.title
            ?? control.targetDevice?.deviceName
            ?? StationMessages.shell("deviceSheet.fallbackDevice")
    }

    var displaySubtitle: String {
        let artist = control.watchedState?.track?.artist
            ?? control.targetDevice?.playing?.track.artist
            ?? ""
        let device = control.targetDevice?.deviceName ?? ""
        if !device.isEmpty {
            return StationMessages.native("connect.controllingRemote", params: ["device": device])
                + (artist.isEmpty ? "" : " · \(artist)")
        }
        return artist
    }

    var isPlaying: Bool {
        control.watchedState?.isPlaying
            ?? control.targetDevice?.playing?.isPlaying
            ?? false
    }

    var positionSec: Double {
        _ = displayTick
        return control.interpolatedPositionSec(localNowMs: Self.nowMs)
    }

    var resumeCandidate: ResumeBannerCandidate? {
        control.resumeCandidate(ownDeviceID: DeviceIdentity.id, localHasPlayback: player.current != nil)
    }

    private static var nowMs: Double { Date().timeIntervalSince1970 * 1000.0 }

    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        player.socket?.register(includeRemoteCommands: enabled)
        if !enabled { reset() }
    }

    func reset() {
        control = RemoteControlStore()
        stopTicker()
    }

    func dismissResumeBanner(_ candidate: ResumeBannerCandidate) {
        control.dismissResumeBanner(for: candidate)
    }

    // MARK: - Device List & Watching

    func handleSocketConnected() async {
        guard isEnabled else { return }
        await refreshDevices()
        if case let .remote(deviceID) = control.target, let socket = player.socket {
            let answer = await socket.watchDevice(deviceID)
            control.applyWatchSnapshot(
                device: answer?.device,
                state: answer?.state,
                serverNowMs: answer?.serverNowMs ?? 0,
                localNowMs: Self.nowMs
            )
            syncTicker()
        }
    }

    func refreshDevices() async {
        guard isEnabled, let client = player.client, let station = player.connection else { return }
        do {
            let snapshot = try await client.playbackDevicesSnapshot(using: station)
            guard player.connection == station else { return }
            control.applyDeviceList(snapshot.devices, serverNowMs: snapshot.serverNowMs, localNowMs: Self.nowMs)
            syncTicker()
        } catch {
            Log.remote.debug("Device snapshot refresh failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func handleDeviceUpdated(_ updated: DeviceUpdated) {
        control.applyDeviceUpdated(updated, localNowMs: Self.nowMs)
        syncTicker()
    }

    func handleDeviceState(_ state: DeviceState) {
        control.applyDeviceState(state, localNowMs: Self.nowMs)
        syncTicker()
    }

    func select(_ target: RemoteTarget) async {
        let socket = player.socket
        if let previousID = control.target.remoteDeviceID, previousID != target.remoteDeviceID {
            socket?.unwatchDevice(previousID)
        }
        switch target {
        case .local:
            control.selectLocal()
            syncTicker()
        case let .remote(deviceID):
            control.selectRemote(deviceID)
            syncTicker()
            if let socket {
                let answer = await socket.watchDevice(deviceID)
                guard control.target == .remote(deviceID) else { return }
                control.applyWatchSnapshot(
                    device: answer?.device,
                    state: answer?.state,
                    serverNowMs: answer?.serverNowMs ?? 0,
                    localNowMs: Self.nowMs
                )
                syncTicker()
            }
        }
    }

    // MARK: - Commands & Transfer

    @discardableResult
    func send(name: String, args: [String: JSONValue] = [:]) async -> Bool {
        guard let deviceID = control.target.remoteDeviceID,
              let client = player.client, let station = player.connection else { return false }
        do {
            let answer = try await client.sendDeviceCommand(deviceID, name: name, args: args, using: station)
            guard answer.status == .applied else { return false }
            control.markPendingCommandRev(answer.rev, now: Date().timeIntervalSince1970)
            return true
        } catch {
            Log.remote.error("Remote command \(name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    func transferHere(from sourceDeviceID: String) async {
        guard let client = player.client, let station = player.connection else { return }
        do {
            _ = try await client.transferPlayback(from: sourceDeviceID, to: DeviceIdentity.id, using: station)
            await select(.local)
            await refreshDevices()
        } catch {
            Log.remote.error("Transfer to iPhone failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func transfer(to targetDeviceID: String) async {
        guard let client = player.client, let station = player.connection else { return }
        do {
            let answer = try await client.transferPlayback(from: DeviceIdentity.id, to: targetDeviceID, using: station)
            if answer.status == .applied {
                control.markPendingCommandRev(answer.rev, now: Date().timeIntervalSince1970)
                await select(.remote(targetDeviceID))
                await refreshDevices()
            }
        } catch {
            Log.remote.error("Transfer to remote device failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Position Ticker

    private func syncTicker() {
        let shouldTick = control.target != .local && control.watchedState?.isPlaying == true
        if shouldTick, tickTask == nil {
            tickTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(500))
                    guard let self, !Task.isCancelled else { return }
                    self.displayTick &+= 1
                }
            }
        } else if !shouldTick {
            stopTicker()
        }
    }

    private func stopTicker() {
        tickTask?.cancel()
        tickTask = nil
    }
}
