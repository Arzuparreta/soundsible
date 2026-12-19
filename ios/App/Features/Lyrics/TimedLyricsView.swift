import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct TimedLyricsView: View {
    @Environment(PlaybackController.self) private var player
    private let design = DesignAppearance()

    @State var document: LyricsDocument
    let canWrite: Bool
    let save: (Int?) async throws -> Int?
    let seek: (Double) -> Void

    @State private var followsPlayback = true
    /// Index of the line being sung; written by `ActiveLineTracker`, read by the rows.
    @State private var active: Int?
    @State private var adjusting = false
    @State private var saving = false
    @State private var saveError: String?

    private var canAdjust: Bool { canWrite && document.timingEditable }
    private var timingTrusted: Bool { document.timingTrusted(player.durationSec) }
    private var aligning: Bool { canAdjust && (adjusting || !timingTrusted) }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if document.enriching {
                        StatusTag(StationMessages.native("lyrics.enriching"), tone: .info, systemImage: "sparkles")
                    }
                    if !timingTrusted && !aligning {
                        Text(StationMessages.native("lyrics.timingUnavailable"))
                            .font(design.font(.label))
                            .foregroundStyle(design.palette.inkSecondary.swiftUIColor)
                    }

                    let lines = document.displayLines
                    ForEach(lines.indices, id: \.self) { index in
                        lyricRow(line: lines[index], at: index, isActive: index == active)
                            .id(index)
                    }

                    if canAdjust && !aligning {
                        ActionButton(StationMessages.main("lyricsPanel.adjust")) {
                            adjusting = true
                        }
                        .disabled(saving)
                    }
                    LyricsCredit(credit: document.credit)
                }
                .frame(maxWidth: 560, alignment: .leading)
                .frame(maxWidth: .infinity)
                .padding(24)
            }
            // The only per-frame reader of the playback position besides the active
            // line's karaoke words: it publishes the active index, so rows never
            // depend on the position themselves.
            .background {
                ActiveLineTracker(document: document, aligning: aligning, active: $active)
            }
            .onScrollPhaseChange { _, phase in
                if phase == .interacting { followsPlayback = false }
            }
            .onChange(of: active, initial: true) { previous, current in
                guard followsPlayback, !aligning else { return }
                center(current, in: proxy, animated: previous != nil && previous != current)
            }
            .onChange(of: followsPlayback) { _, follows in
                if follows && !aligning {
                    let current = document.activeLineIndex(at: player.positionSec, mediaDuration: player.durationSec)
                    center(current, in: proxy, animated: true)
                }
            }
            .safeAreaInset(edge: .bottom) {
                if aligning {
                    calibrationControls
                } else if !followsPlayback && timingTrusted {
                    ActionButton(StationMessages.native("lyrics.followPlayback"), systemImage: "location", tone: .primary) {
                        followsPlayback = true
                    }
                    .padding(.vertical, 8)
                }
            }
        }
        .errorAlert(title: StationMessages.main("lyricsPanel.timingSaveFailed"), message: $saveError)
    }

    private var calibrationControls: some View {
        VStack(spacing: 8) {
            Text(StationMessages.main(timingTrusted ? "lyricsPanel.adjustHint" : "lyricsPanel.alignHint"))
                .font(design.font(.label))
                .multilineTextAlignment(.center)
            HStack {
                if adjusting {
                    Button(StationMessages.main("lyricsPanel.cancelAdjust")) {
                        adjusting = false
                    }
                }
                if document.offsetMs != nil {
                    Button(StationMessages.main("lyricsPanel.resetTiming")) {
                        saveOffset(nil)
                    }
                }
            }
            .buttonStyle(.bordered)
            .disabled(saving)
            if saving { ProgressView() }
        }
        .frame(maxWidth: .infinity)
        .padding()
        .background(.regularMaterial)
    }

    private func saveOffset(_ offset: Int?) {
        guard canAdjust, !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                document.applySavedOffset(try await save(offset))
                adjusting = false
                followsPlayback = true
            } catch is CancellationError {
                return
            } catch {
                saveError = error.localizedDescription
            }
        }
    }

    @ViewBuilder
    private func lyricRow(line: DisplayLyricLine, at index: Int, isActive: Bool) -> some View {
        let label = VStack(alignment: .leading, spacing: 2) {
            if let words = line.words, !words.isEmpty, isActive, !aligning, !design.effectiveReduceMotion {
                KaraokeLine(document: document, words: words, isBackground: line.isBackground)
            } else {
                Text(line.text.isEmpty ? "♪" : line.text)
                    .font(design.font(line.isBackground ? .h3 : .h2, weight: isActive ? .bold : .medium))
                    .foregroundStyle(isActive ? design.palette.inkPrimary.swiftUIColor : design.palette.inkSecondary.swiftUIColor)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(minHeight: 44, alignment: .leading)

        if aligning || timingTrusted {
            Button {
                if aligning {
                    let offset = LyricsTimingPolicy.lyricCalibrationOffset(position: player.positionSec, lineTime: line.time)
                    guard let milliseconds = Int(exactly: offset) else { return }
                    saveOffset(milliseconds)
                } else if let target = document.seekTime(forLineAt: index, mediaDuration: player.durationSec) {
                    followsPlayback = true
                    seek(target)
                }
            } label: {
                label.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(saving)
            .accessibilityAddTraits(isActive ? .isSelected : [])
        } else {
            label
        }
    }

    private func center(_ index: Int?, in proxy: ScrollViewProxy, animated: Bool) {
        withAnimation(animated && !design.effectiveReduceMotion ? .easeInOut(duration: 0.25) : nil) {
            proxy.scrollTo(index ?? 0, anchor: .center)
        }
    }
}

struct LyricsCredit: View {
    let credit: String?
    private let design = DesignAppearance()

    var body: some View {
        if let credit {
            let name = switch credit {
            case "lrclib": "LRCLIB"
            case "netease": "NetEase"
            default: credit
            }
            let label = StationMessages.text(Message(catalogue: "main", key: "lyricsPanel.source", params: ["name": name]))
            if credit == "lrc.red", let url = URL(string: "https://lrc.red") {
                Link(label, destination: url).font(design.font(.caption))
            } else {
                Text(label).font(design.font(.caption)).foregroundStyle(design.palette.inkSecondary.swiftUIColor)
            }
        }
    }
}

/// Publishes which line is active. Owns the per-frame timeline so only this
/// invisible view is re-evaluated as the position moves.
private struct ActiveLineTracker: View {
    @Environment(PlaybackController.self) private var player
    private let design = DesignAppearance()

    let document: LyricsDocument
    let aligning: Bool
    @Binding var active: Int?

    var body: some View {
        TimelineView(.animation(paused: !player.isPlaying || design.effectiveReduceMotion)) { _ in
            let index = aligning
                ? nil
                : document.activeLineIndex(at: player.positionSec, mediaDuration: player.durationSec)
            Color.clear
                .onChange(of: index, initial: true) { _, current in
                    if active != current { active = current }
                }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The active line's words, filled in as the position advances. The only row
/// that reads the position.
private struct KaraokeLine: View {
    @Environment(PlaybackController.self) private var player
    private let design = DesignAppearance()

    let document: LyricsDocument
    let words: [RichWordGroup]
    let isBackground: Bool

    var body: some View {
        TimelineView(.animation(paused: !player.isPlaying)) { _ in
            let position = player.positionSec
            let font: Font = design.font(isBackground ? .h3 : .h2, weight: .bold)
            WrappingRowLayout(horizontalSpacing: 5, verticalSpacing: 4) {
                ForEach(Array(words.enumerated()), id: \.offset) { _, word in
                    HStack(spacing: 0) {
                        ForEach(Array(word.segments.enumerated()), id: \.offset) { _, segment in
                            let fill = document.segmentFill(segment, at: position, mediaDuration: player.durationSec)
                            Text(segment.text)
                                .font(font)
                                .foregroundStyle(
                                    design.palette.inkSecondary.blend(
                                        toward: design.resolvedAccentInk,
                                        by: fill
                                    ).swiftUIColor
                                )
                        }
                    }
                }
            }
        }
    }
}
