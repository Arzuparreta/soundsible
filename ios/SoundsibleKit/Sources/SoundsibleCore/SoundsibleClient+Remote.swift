import Foundation
import SoundsibleContract

extension SoundsibleClient {
    public func playbackDevices(using station: ServerConnection) async throws -> [PlaybackDevice] {
        try Task.checkCancellation()
        guard connection == station else { throw CancellationError() }
        let (data, _) = try await perform("GET", "/api/devices", body: nil, using: station)
        return try decode(PlaybackDeviceList.self, from: data).devices
    }

    public func playbackDevicesSnapshot(
        using station: ServerConnection
    ) async throws -> (devices: [Device], serverNowMs: Int) {
        try Task.checkCancellation()
        guard connection == station else { throw CancellationError() }
        struct DevicesResponse: Decodable {
            let devices: [Device]
            let server_now_ms: Int?
        }
        let (data, _) = try await perform("GET", "/api/devices", body: nil, using: station)
        let decoded = try decode(DevicesResponse.self, from: data)
        return (decoded.devices, decoded.server_now_ms ?? 0)
    }

    public func playOnDevice(
        _ deviceID: String,
        track: RemotePlaybackTrack,
        using station: ServerConnection
    ) async throws -> RemotePlaybackAnswer {
        try Task.checkCancellation()
        guard connection == station else { throw CancellationError() }
        guard !deviceID.isEmpty,
              let segment = deviceID.addingPercentEncoding(withAllowedCharacters: .soundsibleRefSegment) else {
            throw SoundsibleError.transport("Could not encode the playback device ID.")
        }
        let body = try encoder.encode(RemotePlayRequest(track: track))
        let (data, response) = try await perform(
            "POST",
            "/api/devices/\(segment)/commands",
            body: body,
            using: station,
            acceptsCommandFailure: true,
            timeout: 10
        )
        let answer = try decode(RemotePlaybackAnswer.self, from: data)
        guard (200..<300).contains(response.statusCode) == (answer.status == .applied) else {
            throw SoundsibleError.decoding("Playback command status did not match its HTTP response.")
        }
        return answer
    }

    public func sendDeviceCommand(
        _ deviceID: String,
        name: String,
        args: [String: JSONValue] = [:],
        using station: ServerConnection
    ) async throws -> RemotePlaybackAnswer {
        try Task.checkCancellation()
        guard connection == station else { throw CancellationError() }
        guard !deviceID.isEmpty,
              let segment = deviceID.addingPercentEncoding(withAllowedCharacters: .soundsibleRefSegment) else {
            throw SoundsibleError.transport("Could not encode the playback device ID.")
        }
        struct CommandBody: Encodable {
            let name: String
            let args: [String: JSONValue]
        }
        let body = try encoder.encode(CommandBody(name: name, args: args))
        let (data, response) = try await perform(
            "POST",
            "/api/devices/\(segment)/commands",
            body: body,
            using: station,
            acceptsCommandFailure: true,
            timeout: 10
        )
        let answer = try decode(RemotePlaybackAnswer.self, from: data)
        guard (200..<300).contains(response.statusCode) == (answer.status == .applied) else {
            throw SoundsibleError.decoding("Playback command status did not match its HTTP response.")
        }
        return answer
    }

    public func transferPlayback(
        from sourceDeviceID: String,
        to targetDeviceID: String,
        using station: ServerConnection
    ) async throws -> RemotePlaybackAnswer {
        try Task.checkCancellation()
        guard connection == station else { throw CancellationError() }
        guard !sourceDeviceID.isEmpty, !targetDeviceID.isEmpty, sourceDeviceID != targetDeviceID else {
            throw SoundsibleError.transport("Transfer requires two distinct playback devices.")
        }
        struct TransferBody: Encodable {
            let from_device_id: String
            let to_device_id: String
        }
        let body = try encoder.encode(TransferBody(from_device_id: sourceDeviceID, to_device_id: targetDeviceID))
        let (data, response) = try await perform(
            "POST",
            "/api/devices/transfer",
            body: body,
            using: station,
            acceptsCommandFailure: true,
            timeout: 15
        )
        let answer = try decode(RemotePlaybackAnswer.self, from: data)
        guard (200..<300).contains(response.statusCode) == (answer.status == .applied) else {
            throw SoundsibleError.decoding("Transfer response status did not match its HTTP response.")
        }
        return answer
    }
}
