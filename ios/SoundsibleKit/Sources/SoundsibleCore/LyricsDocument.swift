import Foundation
import SoundsibleContract

public typealias LyricsLine = LyricsReadLine

public enum LyricsStatus: Equatable, Sendable {
    case ready, pending, notFound, unavailable
}

public struct RichWordGroup: Equatable, Sendable {
    public struct Segment: Equatable, Sendable {
        public let startMs: Double
        public let endMs: Double
        public let text: String

        public init(startMs: Double, endMs: Double, text: String) {
            self.startMs = startMs
            self.endMs = endMs
            self.text = text
        }
    }

    public let segments: [Segment]
    public let trailingSpace: Bool

    public init(segments: [Segment], trailingSpace: Bool) {
        self.segments = segments
        self.trailingSpace = trailingSpace
    }
}

public struct DisplayLyricLine: Equatable, Sendable {
    public let time: Double
    public let endTime: Double?
    public let text: String
    public let isBackground: Bool
    public let words: [RichWordGroup]?
}

public struct LyricsDocument: Equatable, Sendable {
    public let status: LyricsStatus
    public let lines: [LyricsLine]
    public let plain: String?
    public let instrumental: Bool
    public let credit: String?
    public let enriching: Bool
    public let richSynced: RichSyncedLyrics?

    private let lineTimes: [Double]
    public private(set) var offsetMs: Int?
    public let timingEditable: Bool
    private let timingSafe: Bool
    private let syncedDuration: Double?

    public init(_ response: LyricsReadResponse) {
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
        enriching = response.enriching == true
        richSynced = response.richSynced
        offsetMs = response.offsetMs
        timingEditable = response.timingEditable == true
        timingSafe = response.timingSafe
        syncedDuration = response.syncedDuration
    }

    public var displayLines: [DisplayLyricLine] {
        if let richSynced, !richSynced.lines.isEmpty {
            let resolved = Self.richToDisplayLines(richSynced)
            if !resolved.isEmpty { return resolved }
        }
        return lines.map { line in
            DisplayLyricLine(time: line.time, endTime: nil, text: line.text, isBackground: false, words: nil)
        }
    }

    public func activeLineIndex(at position: Double, mediaDuration: Double?) -> Int? {
        guard position.isFinite, timingTrusted(mediaDuration) else { return nil }
        let adjusted = LyricsTimingPolicy.lyricPosition(position, offsetMs: Double(offsetMs ?? 0))
        let times = displayLines.map(\.time)
        let index = LyricsTimingPolicy.lyricActiveLineIndex(times, time: adjusted)
        return index >= 0 ? index : nil
    }

    public func seekTime(forLineAt index: Int, mediaDuration: Double?) -> Double? {
        let items = displayLines
        guard items.indices.contains(index), timingTrusted(mediaDuration) else { return nil }
        return LyricsTimingPolicy.lyricSeekTime(items[index].time, offsetMs: Double(offsetMs ?? 0))
    }

    public func segmentFill(_ segment: RichWordGroup.Segment, at position: Double, mediaDuration: Double?) -> Double {
        guard position.isFinite, timingTrusted(mediaDuration) else { return 0 }
        let positionMs = LyricsTimingPolicy.lyricPosition(position, offsetMs: Double(offsetMs ?? 0)) * 1000
        return LyricsKaraokePolicy.segmentFill(startMs: segment.startMs, endMs: segment.endMs, positionMs: positionMs)
    }

    public mutating func applySavedOffset(_ offsetMs: Int?) {
        self.offsetMs = offsetMs
    }

    public func timingTrusted(_ mediaDuration: Double?) -> Bool {
        status == .ready && LyricsTimingPolicy.lyricsTimingTrusted(
            timingSafe: timingSafe, audio: mediaDuration, synced: syncedDuration, offsetMs: offsetMs
        )
    }

    /// Groups contiguous syllable segments into non-breaking words matching `ui_web/src/main/lib/lrc.ts`.
    public static func groupRichWords(
        _ segments: [RichSyncedSegment],
        lineStartMs: Int = 0,
        lineEndMs: Int? = nil
    ) -> [RichWordGroup] {
        var resolved: [RichSyncedSegment] = []
        resolved.reserveCapacity(segments.count)
        let fallbackEnd = lineEndMs ?? lineStartMs
        for (idx, seg) in segments.enumerated() {
            let start = seg.t ?? (resolved.last?.e ?? lineStartMs)
            let nextStart = segments.indices.contains(idx + 1) ? segments[idx + 1].t : nil
            let end = seg.e ?? nextStart ?? max(start, fallbackEnd)
            resolved.append(RichSyncedSegment(t: start, e: end, x: seg.x))
        }

        var words: [(segments: [RichWordGroup.Segment], trailingSpace: Bool)] = []
        var current: [RichWordGroup.Segment] = []

        for seg in resolved where !seg.x.isEmpty {
            let hasLeading = seg.x.first?.isWhitespace == true
            let hasTrailing = seg.x.last?.isWhitespace == true
            let trimmed = seg.x.trimmingCharacters(in: .whitespacesAndNewlines)
            if hasLeading, !current.isEmpty {
                words.append((current, true))
                current = []
            }
            if !trimmed.isEmpty {
                current.append(RichWordGroup.Segment(
                    startMs: Double(seg.t ?? lineStartMs),
                    endMs: Double(seg.e ?? lineEndMs ?? lineStartMs),
                    text: trimmed
                ))
            }
            if hasTrailing, !current.isEmpty {
                words.append((current, true))
                current = []
            }
        }
        if !current.isEmpty {
            words.append((current, false))
        }
        if !words.isEmpty {
            words[words.count - 1].trailingSpace = false
        }
        return words.map { RichWordGroup(segments: $0.segments, trailingSpace: $0.trailingSpace) }
    }

    public static func richToDisplayLines(_ rich: RichSyncedLyrics) -> [DisplayLyricLine] {
        var out: [DisplayLyricLine] = []
        for (idx, line) in rich.lines.enumerated() where !line.s.isEmpty {
            let nextLineStart = rich.lines.indices.contains(idx + 1) ? rich.lines[idx + 1].t : nil
            let lineEnd = line.e ?? nextLineStart
            let words = groupRichWords(line.s, lineStartMs: line.t, lineEndMs: lineEnd)
            let text = words
                .map { $0.segments.map(\.text).joined() + ($0.trailingSpace ? " " : "") }
                .joined()
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let endTime: Double? = if let e = line.e, e >= line.t {
                Double(e) / 1000.0
            } else {
                nil
            }
            out.append(DisplayLyricLine(
                time: Double(line.t) / 1000.0,
                endTime: endTime,
                text: text,
                isBackground: line.bg == true,
                words: words
            ))
        }
        return out
    }
}
