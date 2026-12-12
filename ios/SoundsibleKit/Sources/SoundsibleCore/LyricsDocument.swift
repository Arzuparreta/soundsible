import SoundsibleContract

public typealias LyricsLine = LyricsReadLine

public enum LyricsStatus: Equatable, Sendable {
    case ready, pending, notFound, unavailable
}

public struct LyricsDocument: Equatable, Sendable {
    public let status: LyricsStatus
    public let lines: [LyricsLine]
    public let plain: String?
    public let instrumental: Bool
    public let credit: String?

    private let lineTimes: [Double]
    public private(set) var offsetMs: Int?
    public let timingEditable: Bool
    private let timingSafe: Bool
    private let syncedDuration: Double?

    init(_ response: LyricsReadResponse) {
        status = switch response.status {
        case .ready: .ready
        case .pending: .pending
        case .notFound: .notFound
        case .unavailable, .unknown: .unavailable
        }
        lines = response.lines
        lineTimes = response.lines.map(\.time)
        plain = response.plain
        instrumental = response.instrumental
        credit = response.credit
        offsetMs = response.offsetMs
        timingEditable = response.timingEditable == true
        timingSafe = response.timingSafe
        syncedDuration = response.syncedDuration
    }

    public func activeLineIndex(at position: Double, mediaDuration: Double?) -> Int? {
        guard position.isFinite, timingTrusted(mediaDuration) else { return nil }
        let time = LyricsTimingPolicy.lyricPosition(position, offsetMs: Double(offsetMs ?? 0))
        let index = LyricsTimingPolicy.lyricActiveLineIndex(lineTimes, time: time)
        return index >= 0 ? index : nil
    }

    public func seekTime(forLineAt index: Int, mediaDuration: Double?) -> Double? {
        guard lines.indices.contains(index), timingTrusted(mediaDuration) else { return nil }
        return LyricsTimingPolicy.lyricSeekTime(lines[index].time, offsetMs: Double(offsetMs ?? 0))
    }

    public mutating func applySavedOffset(_ offsetMs: Int?) {
        self.offsetMs = offsetMs
    }

    public func timingTrusted(_ mediaDuration: Double?) -> Bool {
        status == .ready && LyricsTimingPolicy.lyricsTimingTrusted(
            timingSafe: timingSafe, audio: mediaDuration, synced: syncedDuration, offsetMs: offsetMs
        )
    }
}
