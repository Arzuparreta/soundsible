import Foundation
import SoundsibleContract
import SoundsibleCore
import UIKit
@preconcurrency import SocketIO

enum StationEvent: Sendable {
    case connected
    case libraryUpdated(CollectionChanged)
    case favouritesUpdated(CollectionChanged)
    case savedEntitiesUpdated(CollectionChanged)
    case loudnessUpdated
    case downloaderUpdate(DownloaderUpdate)
    case downloaderLog(DownloaderLog)
    case discoveryFeedReady(DiscoveryFeedReady)
    case deviceUpdated(DeviceUpdated)
    case deviceState(DeviceState)
}

@MainActor
final class StationSocket {
    enum CommandAck: Sendable {
        case applied(rev: Int, state: [String: JSONValue]?)
        case rejected(reason: String)

        func payload() -> [String: Any] {
            switch self {
            case let .applied(rev, state):
                var out: [String: Any] = ["status": "applied", "rev": rev]
                if let state,
                   let data = try? JSONEncoder().encode(state),
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    out["state"] = obj
                }
                return out
            case let .rejected(reason):
                return ["status": "rejected", "reason": reason]
            }
        }
    }

    private let manager: SocketManager
    private let instanceID: String
    private let onEvent: @MainActor (StationEvent) -> Void
    private let onCommand: @MainActor (DeviceCommand, String) async -> CommandAck
    private var commandTail: Task<Void, Never>?
    private var isDisconnected = false

    init(
        connection: ServerConnection,
        instanceID: String,
        onEvent: @escaping @MainActor (StationEvent) -> Void,
        onCommand: @escaping @MainActor (DeviceCommand, String) async -> CommandAck
    ) {
        self.instanceID = instanceID
        self.onEvent = onEvent
        self.onCommand = onCommand
        self.manager = SocketManager(
            socketURL: connection.baseURL,
            config: [
                .handleQueue(.main),
                .extraHeaders(["Authorization": "Bearer \(connection.token)"]),
                .forceWebsockets(true),
                .reconnects(true),
            ]
        )

        let socket = manager.defaultSocket
        socket.on(clientEvent: .connect) { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.onEvent(.connected)
            }
        }
        socket.on(clientEvent: .error) { payload, _ in
            MainActor.assumeIsolated {
                Log.socket.error("Socket error: \(String(describing: payload.first), privacy: .private)")
            }
        }
        socket.on("device_command") { [weak self] payload, ack in
            MainActor.assumeIsolated {
                self?.handleCommand(payload: payload, ack: ack)
            }
        }
        socket.on("library_updated") { [weak self] payload, _ in
            MainActor.assumeIsolated {
                if let event = Self.decodePayload(CollectionChanged.self, from: payload) {
                    self?.onEvent(.libraryUpdated(event))
                }
            }
        }
        socket.on("favourites_updated") { [weak self] payload, _ in
            MainActor.assumeIsolated {
                if let event = Self.decodePayload(CollectionChanged.self, from: payload) {
                    self?.onEvent(.favouritesUpdated(event))
                }
            }
        }
        socket.on("saved_entities_updated") { [weak self] payload, _ in
            MainActor.assumeIsolated {
                if let event = Self.decodePayload(CollectionChanged.self, from: payload) {
                    self?.onEvent(.savedEntitiesUpdated(event))
                }
            }
        }
        socket.on("loudness_updated") { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.onEvent(.loudnessUpdated)
            }
        }
        socket.on("downloader_update") { [weak self] payload, _ in
            MainActor.assumeIsolated {
                if let event = Self.decodePayload(DownloaderUpdate.self, from: payload) {
                    self?.onEvent(.downloaderUpdate(event))
                }
            }
        }
        socket.on("downloader_log") { [weak self] payload, _ in
            MainActor.assumeIsolated {
                if let event = Self.decodePayload(DownloaderLog.self, from: payload) {
                    self?.onEvent(.downloaderLog(event))
                }
            }
        }
        socket.on("discovery_feed_ready") { [weak self] payload, _ in
            MainActor.assumeIsolated {
                if let event = Self.decodePayload(DiscoveryFeedReady.self, from: payload) {
                    self?.onEvent(.discoveryFeedReady(event))
                }
            }
        }
        socket.on("device_updated") { [weak self] payload, _ in
            MainActor.assumeIsolated {
                if let event = Self.decodePayload(DeviceUpdated.self, from: payload) {
                    self?.onEvent(.deviceUpdated(event))
                }
            }
        }
        socket.on("device_state") { [weak self] payload, _ in
            MainActor.assumeIsolated {
                if let event = Self.decodePayload(DeviceState.self, from: payload) {
                    self?.onEvent(.deviceState(event))
                }
            }
        }
        socket.connect()
    }

    func register(includeRemoteCommands: Bool) {
        let socket = manager.defaultSocket
        guard socket.status == .connected else { return }
        let registration = PlaybackRegistration(
            deviceId: DeviceIdentity.id,
            deviceName: DeviceIdentity.name,
            deviceType: "ios",
            formFactor: UIDevice.current.userInterfaceIdiom == .pad ? "tablet" : "phone",
            instanceId: instanceID,
            protocol: 1,
            commands: includeRemoteCommands ? RemoteCommand.supportedIOSNames : []
        )
        guard let data = try? JSONEncoder().encode(registration),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }
        socket.emit("playback_register", payload)
    }

    func watchDevice(_ deviceID: String) async -> WatchDeviceAnswer? {
        guard !isDisconnected else { return nil }
        let socket = manager.defaultSocket
        guard socket.status == .connected else { return nil }
        return await withCheckedContinuation { continuation in
            socket.emitWithAck("watch_device", ["device_id": deviceID]).timingOut(after: 5) { payload in
                MainActor.assumeIsolated {
                    guard let value = payload.first as? [String: Any],
                          let data = try? JSONSerialization.data(withJSONObject: value),
                          let answer = try? JSONDecoder().decode(WatchDeviceAnswer.self, from: data) else {
                        continuation.resume(returning: nil)
                        return
                    }
                    continuation.resume(returning: answer)
                }
            }
        }
    }

    func unwatchDevice(_ deviceID: String) {
        let socket = manager.defaultSocket
        guard socket.status == .connected else { return }
        socket.emit("unwatch_device", ["device_id": deviceID])
    }

    func disconnect() {
        isDisconnected = true
        commandTail?.cancel()
        commandTail = nil
        manager.defaultSocket.removeAllHandlers()
        manager.disconnect()
    }

    // MARK: - Event handling

    private func handleCommand(payload: [Any], ack: SocketAckEmitter) {
        let ackBox = AckBox(ack: ack)
        guard let value = payload.first as? [String: Any],
              let data = try? JSONSerialization.data(withJSONObject: value),
              let command = try? JSONDecoder().decode(DeviceCommand.self, from: data) else {
            ackBox.ack.with(["status": "rejected", "reason": "invalid"])
            return
        }
        let previous = commandTail
        let instanceID = self.instanceID
        commandTail = Task { [weak self] in
            await previous?.value
            guard let self, !self.isDisconnected, !Task.isCancelled else {
                ackBox.ack.with(["status": "rejected", "reason": "invalid_state"])
                return
            }
            let result = await self.onCommand(command, instanceID)
            guard !self.isDisconnected, !Task.isCancelled else {
                ackBox.ack.with(["status": "rejected", "reason": "invalid_state"])
                return
            }
            ackBox.ack.with(result.payload())
        }
    }

    private struct AckBox: @unchecked Sendable {
        let ack: SocketAckEmitter
    }

    private static func decodePayload<T: Decodable>(_ type: T.Type, from payload: [Any]) -> T? {
        guard let value = payload.first, JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
