import Foundation
@preconcurrency import SocketIO
import SoundsibleContract
import SoundsibleCore
import UIKit

/// The station socket is owned by the app so the runtime can stay Foundation-only.
@MainActor
final class DeviceSession {
    private let manager: SocketManager
    private let instanceID: String
    private weak var player: PlayerModel?
    private var commandTail: Task<Void, Never>?

    init(connection: ServerConnection, instanceID: String, player: PlayerModel) {
        self.instanceID = instanceID
        self.player = player
        manager = SocketManager(socketURL: connection.baseURL, config: [
            .handleQueue(.main),
            .extraHeaders(["Authorization": "Bearer \(connection.token)"]),
            .forceWebsockets(true),
            .reconnects(true),
        ])
        let socket = manager.defaultSocket
        socket.on(clientEvent: .connect) { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.register()
                self?.player?.publishAfterReconnect()
            }
        }
        socket.on("device_command") { [weak self] payload, ack in
            MainActor.assumeIsolated {
                guard let self, let player = self.player,
                      let value = payload.first as? [String: Any],
                      let data = try? JSONSerialization.data(withJSONObject: value),
                      let event = try? JSONDecoder().decode(DeviceCommand.self, from: data)
                else {
                    ack.with(["status": "rejected", "reason": "invalid"])
                    return
                }
                let previous = self.commandTail
                self.commandTail = Task {
                    await previous?.value
                    guard !Task.isCancelled, self.player != nil else {
                        ack.with(["status": "rejected", "reason": "invalid_state"])
                        return
                    }
                    switch await player.executeRemote(event, instanceID: self.instanceID) {
                    case let .applied(revision):
                        ack.with(["status": "applied", "rev": revision])
                    case let .rejected(reason):
                        ack.with(["status": "rejected", "reason": reason])
                    }
                }
            }
        }
        socket.connect()
    }

    func register() {
        let socket = manager.defaultSocket
        guard socket.status == .connected else { return }
        let registration = PlaybackRegistration(
            deviceId: DeviceIdentity.id, deviceName: DeviceIdentity.name, deviceType: "ios",
            formFactor: UIDevice.current.userInterfaceIdiom == .pad ? "tablet" : "phone",
            instanceId: instanceID, protocol: 1, commands: RemoteTransportCommand.names
        )
        guard let data = try? JSONEncoder().encode(registration),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return }
        socket.emit("playback_register", payload)
    }

    func disconnect() {
        commandTail?.cancel()
        commandTail = nil
        manager.defaultSocket.removeAllHandlers()
        manager.disconnect()
        player = nil
    }
}
