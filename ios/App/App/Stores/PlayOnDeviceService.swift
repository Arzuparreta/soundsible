import Foundation
import SoundsibleContract
import SoundsibleCore

/// Sends one track to another device's player ("Play on…"), in the account
/// scope that may control playback.
@MainActor
final class PlayOnDeviceService {
    private let session: StationSessionStore
    private let client: SoundsibleClient

    init(session: StationSessionStore, client: SoundsibleClient) {
        self.session = session
        self.client = client
    }

    var scope: AccountScope? { session.remotePlaybackScope }

    var canControlRemote: Bool { scope != nil }

    private func liveStation(in scope: AccountScope) throws -> ServerConnection {
        guard !Task.isCancelled, session.remotePlaybackScope == scope, case let .paired(station) = session.phase,
              session.tokenStore.load() == station else { throw CancellationError() }
        return station
    }

    func devices(in scope: AccountScope) async throws -> [PlaybackDevice] {
        let station = try liveStation(in: scope)
        let devices = try await client.playbackDevices(using: station)
        _ = try liveStation(in: scope)
        return devices.filter { $0.id != DeviceIdentity.id }
    }

    func play(
        _ track: RemotePlaybackTrack, on device: PlaybackDevice, in scope: AccountScope
    ) async throws -> RemotePlaybackAnswer {
        let station = try liveStation(in: scope)
        guard device.id != DeviceIdentity.id, device.unavailableReason == nil else { throw CancellationError() }
        let answer = try await client.playOnDevice(device.id, track: track, using: station)
        _ = try liveStation(in: scope)
        return answer
    }
}
