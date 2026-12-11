import SoundsibleContract

public enum RemoteTransportCommand: Equatable, Sendable {
    case play, pause, next, previous
    case seek(Double)
    case shuffle(Bool)
    case repeatMode(RepeatMode)
    case stopRadio

    public static let names = [
        "transport.play", "transport.pause", "transport.next", "transport.previous",
        "transport.seek", "transport.set_shuffle", "transport.set_repeat", "radio.stop",
    ]

    public init?(_ command: DeviceCommand) {
        let args = command.args ?? [:]
        switch command.name {
        case "transport.play" where args.isEmpty: self = .play
        case "transport.pause" where args.isEmpty: self = .pause
        case "transport.next" where args.isEmpty: self = .next
        case "transport.previous" where args.isEmpty: self = .previous
        case "radio.stop" where args.isEmpty: self = .stopRadio
        case "transport.seek":
            guard args.count == 1, case let .number(position) = args["position_sec"],
                  (0...604_800).contains(position) else { return nil }
            self = .seek(position)
        case "transport.set_shuffle":
            guard args.count == 1, case let .bool(enabled) = args["on"] else { return nil }
            self = .shuffle(enabled)
        case "transport.set_repeat":
            guard args.count == 1, case let .string(value) = args["mode"],
                  let mode = RepeatMode(rawValue: value) else { return nil }
            self = .repeatMode(mode)
        default: return nil
        }
    }
}
