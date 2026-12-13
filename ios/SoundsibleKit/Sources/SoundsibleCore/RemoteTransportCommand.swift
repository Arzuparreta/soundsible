import Foundation
import SoundsibleContract

public enum QueueAddPosition: String, Codable, Sendable {
    case next
    case end
}

public enum RemoteCommand: Equatable, Sendable {
    case play
    case pause
    case next
    case previous
    case seek(Double)
    case setShuffle(Bool)
    case setRepeat(RepeatMode)
    case setVolume(Double)
    case setMuted(Bool)
    case playTracks(tracks: [[String: JSONValue]], index: Int, context: [String: JSONValue]?)
    case queueAdd(track: [String: JSONValue], at: QueueAddPosition)
    case queueMove(queueID: String, beforeQueueID: String?)
    case queueRemove(queueID: String)
    case queuePlayEntry(queueID: String)
    case radioStart(track: [String: JSONValue])
    case radioStop
    case djStart(tracks: [[String: JSONValue]], label: String)
    case djStartFromCurrent
    case djStop
    case djPlace(tracks: [[String: JSONValue]], beforeQueueID: String?)
    case djPromote(queueID: String)
    case djAvoid(queueID: String)
    case djAddSource(tracks: [[String: JSONValue]], label: String)
    case djRemoveSource(sourceID: String)
    case djChangeSession(tracks: [[String: JSONValue]], label: String)
    case djRepair
    case djSetMixing(Bool)
    case sessionExport
    case sessionImport(state: [String: JSONValue])
    case sessionRelease

    /// Every remote command declared in `shared/remote/commands.json`.
    public static let allNames: [String] = [
        "transport.play",
        "transport.pause",
        "transport.next",
        "transport.previous",
        "transport.seek",
        "transport.set_shuffle",
        "transport.set_repeat",
        "transport.set_volume",
        "transport.set_muted",
        "play.tracks",
        "queue.add",
        "queue.move",
        "queue.remove",
        "queue.play_entry",
        "radio.start",
        "radio.stop",
        "dj.start",
        "dj.start_from_current",
        "dj.stop",
        "dj.place",
        "dj.promote",
        "dj.avoid",
        "dj.add_source",
        "dj.remove_source",
        "dj.change_session",
        "dj.repair",
        "dj.set_mixing",
        "session.export",
        "session.import",
        "session.release",
    ]

    /// Commands the iPhone player handles (`docs/internal/remote/CONTRACT.md`:
    /// hardware buttons own volume on iOS, so `transport.set_volume` and `transport.set_muted` are omitted).
    public static let supportedIOSNames: [String] = allNames.filter {
        $0 != "transport.set_volume" && $0 != "transport.set_muted"
    }

    public init?(_ command: DeviceCommand) {
        let args = command.args ?? [:]
        switch command.name {
        case "transport.play":
            guard args.isEmpty else { return nil }
            self = .play
        case "transport.pause":
            guard args.isEmpty else { return nil }
            self = .pause
        case "transport.next":
            guard args.isEmpty else { return nil }
            self = .next
        case "transport.previous":
            guard args.isEmpty else { return nil }
            self = .previous
        case "transport.seek":
            guard args.count == 1,
                  case let .number(position)? = args["position_sec"],
                  position.isFinite,
                  (0...604_800).contains(position) else { return nil }
            self = .seek(position)
        case "transport.set_shuffle":
            guard args.count == 1, case let .bool(on)? = args["on"] else { return nil }
            self = .setShuffle(on)
        case "transport.set_repeat":
            guard args.count == 1,
                  case let .string(raw)? = args["mode"],
                  let mode = RepeatMode(rawValue: raw) else { return nil }
            self = .setRepeat(mode)
        case "transport.set_volume":
            guard args.count == 1,
                  case let .number(level)? = args["level"],
                  level.isFinite,
                  (0...1).contains(level) else { return nil }
            self = .setVolume(level)
        case "transport.set_muted":
            guard args.count == 1, case let .bool(on)? = args["on"] else { return nil }
            self = .setMuted(on)
        case "play.tracks":
            guard let tracks = Self.trackArray(args["tracks"]),
                  let indexValue = Self.int(args["index"]),
                  tracks.indices.contains(indexValue),
                  Set(args.keys).isSubset(of: ["tracks", "index", "context"]),
                  let context = Self.optionalObject(args["context"]) else { return nil }
            self = .playTracks(tracks: tracks, index: indexValue, context: context)
        case "queue.add":
            guard args.count == 2,
                  case let .object(track)? = args["track"],
                  Self.isValidTrackObject(track),
                  case let .string(rawAt)? = args["at"],
                  let at = QueueAddPosition(rawValue: rawAt) else { return nil }
            self = .queueAdd(track: track, at: at)
        case "queue.move":
            guard let queueID = Self.nonEmptyString(args["queue_id"]),
                  Set(args.keys).isSubset(of: ["queue_id", "before_queue_id"]),
                  let before = Self.optionalString(args["before_queue_id"]) else { return nil }
            self = .queueMove(queueID: queueID, beforeQueueID: before)
        case "queue.remove":
            guard args.count == 1, let queueID = Self.nonEmptyString(args["queue_id"]) else { return nil }
            self = .queueRemove(queueID: queueID)
        case "queue.play_entry":
            guard args.count == 1, let queueID = Self.nonEmptyString(args["queue_id"]) else { return nil }
            self = .queuePlayEntry(queueID: queueID)
        case "radio.start":
            guard args.count == 1,
                  case let .object(track)? = args["track"],
                  Self.isValidTrackObject(track) else { return nil }
            self = .radioStart(track: track)
        case "radio.stop":
            guard args.isEmpty else { return nil }
            self = .radioStop
        case "dj.start":
            guard args.count == 2,
                  let tracks = Self.trackArray(args["tracks"]),
                  let label = Self.nonEmptyString(args["label"]) else { return nil }
            self = .djStart(tracks: tracks, label: label)
        case "dj.start_from_current":
            guard args.isEmpty else { return nil }
            self = .djStartFromCurrent
        case "dj.stop":
            guard args.isEmpty else { return nil }
            self = .djStop
        case "dj.place":
            guard let tracks = Self.trackArray(args["tracks"]),
                  Set(args.keys).isSubset(of: ["tracks", "before_queue_id"]),
                  let before = Self.optionalString(args["before_queue_id"]) else { return nil }
            self = .djPlace(tracks: tracks, beforeQueueID: before)
        case "dj.promote":
            guard args.count == 1, let queueID = Self.nonEmptyString(args["queue_id"]) else { return nil }
            self = .djPromote(queueID: queueID)
        case "dj.avoid":
            guard args.count == 1, let queueID = Self.nonEmptyString(args["queue_id"]) else { return nil }
            self = .djAvoid(queueID: queueID)
        case "dj.add_source":
            guard args.count == 2,
                  let tracks = Self.trackArray(args["tracks"]),
                  let label = Self.nonEmptyString(args["label"]) else { return nil }
            self = .djAddSource(tracks: tracks, label: label)
        case "dj.remove_source":
            guard args.count == 1, let sourceID = Self.nonEmptyString(args["source_id"]) else { return nil }
            self = .djRemoveSource(sourceID: sourceID)
        case "dj.change_session":
            guard args.count == 2,
                  let tracks = Self.trackArray(args["tracks"]),
                  let label = Self.nonEmptyString(args["label"]) else { return nil }
            self = .djChangeSession(tracks: tracks, label: label)
        case "dj.repair":
            guard args.isEmpty else { return nil }
            self = .djRepair
        case "dj.set_mixing":
            guard args.count == 1, case let .bool(on)? = args["on"] else { return nil }
            self = .djSetMixing(on)
        case "session.export":
            guard args.isEmpty else { return nil }
            self = .sessionExport
        case "session.import":
            guard args.count == 1, case let .object(state)? = args["state"] else { return nil }
            self = .sessionImport(state: state)
        case "session.release":
            guard args.isEmpty else { return nil }
            self = .sessionRelease
        default:
            return nil
        }
    }

    // MARK: - Argument helpers

    private static func isValidTrackObject(_ object: [String: JSONValue]) -> Bool {
        nonEmptyString(object["id"]) != nil && nonEmptyString(object["title"]) != nil
    }

    private static func trackArray(_ value: JSONValue?) -> [[String: JSONValue]]? {
        guard case let .array(items)? = value, !items.isEmpty else { return nil }
        var out: [[String: JSONValue]] = []
        out.reserveCapacity(items.count)
        for entry in items {
            guard case let .object(obj) = entry, isValidTrackObject(obj) else { return nil }
            out.append(obj)
        }
        return out
    }

    private static func int(_ value: JSONValue?) -> Int? {
        guard case let .number(num)? = value, num.isFinite, num.rounded(.towardZero) == num else { return nil }
        return Int(exactly: num)
    }

    private static func nonEmptyString(_ value: JSONValue?) -> String? {
        guard case let .string(raw)? = value else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func optionalString(_ value: JSONValue?) -> String?? {
        switch value {
        case nil, .null:
            return .some(nil)
        case let .string(raw):
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : .some(trimmed)
        default:
            return nil
        }
    }

    private static func optionalObject(_ value: JSONValue?) -> [String: JSONValue]?? {
        switch value {
        case nil, .null:
            return .some(nil)
        case let .object(obj):
            return .some(obj)
        default:
            return nil
        }
    }
}

/// Legacy subset preserved for callers expecting transport-only commands.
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
        guard let parsed = RemoteCommand(command) else { return nil }
        switch parsed {
        case .play: self = .play
        case .pause: self = .pause
        case .next: self = .next
        case .previous: self = .previous
        case let .seek(position): self = .seek(position)
        case let .setShuffle(enabled): self = .shuffle(enabled)
        case let .setRepeat(mode): self = .repeatMode(mode)
        case .radioStop: self = .stopRadio
        default: return nil
        }
    }
}
