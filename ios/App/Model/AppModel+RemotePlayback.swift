import Foundation
import SoundsibleContract
import SoundsibleCore

extension AppModel {
    var remotePlaybackOwner: String? {
        guard case .paired = phase,
              case let .compatible(session) = stationSession,
              let account = session.account,
              account.scopes.contains("playback:control"),
              capabilities.contains(.remote) else { return nil }
        return "\(pairingGeneration):\(account.id)"
    }

    var canControlRemote: Bool {
        remotePlaybackOwner != nil
    }

    private func remotePlaybackStation(owner: String) throws -> ServerConnection {
        guard !Task.isCancelled, remotePlaybackOwner == owner, case let .paired(station) = phase,
              tokenStore.load() == station else { throw CancellationError() }
        return station
    }

    func remotePlaybackDevices(owner: String) async throws -> [PlaybackDevice] {
        let station = try remotePlaybackStation(owner: owner)
        let devices = try await client.playbackDevices(using: station)
        _ = try remotePlaybackStation(owner: owner)
        return devices.filter { $0.id != DeviceIdentity.id }
    }

    func remoteDevicesSnapshot(owner: String) async throws -> (devices: [Device], serverNowMs: Int) {
        let station = try remotePlaybackStation(owner: owner)
        let snapshot = try await client.playbackDevicesSnapshot(using: station)
        _ = try remotePlaybackStation(owner: owner)
        return snapshot
    }

    func playRemotely(
        _ track: RemotePlaybackTrack, on device: PlaybackDevice, owner: String
    ) async throws -> RemotePlaybackAnswer {
        let station = try remotePlaybackStation(owner: owner)
        guard device.id != DeviceIdentity.id, device.unavailableReason == nil else { throw CancellationError() }
        let answer = try await client.playOnDevice(device.id, track: track, using: station)
        _ = try remotePlaybackStation(owner: owner)
        return answer
    }

    func transferPlayback(
        from sourceDeviceID: String,
        to targetDeviceID: String,
        owner: String
    ) async throws -> RemotePlaybackAnswer {
        let station = try remotePlaybackStation(owner: owner)
        let answer = try await client.transferPlayback(from: sourceDeviceID, to: targetDeviceID, using: station)
        _ = try remotePlaybackStation(owner: owner)
        return answer
    }
}
