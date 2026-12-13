import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI

struct NowPlayingLyricsView: View {
    @Environment(AppModel.self) private var model
    @Environment(PlayerModel.self) private var player
    @Environment(\.dismiss) private var dismiss

    @State private var manualRefresh = UUID()

    private struct SourceID: Hashable {
        let pairing: UUID
        let account: String?
        let occurrence: UUID?
        let ref: Ref
        let refreshToken: UUID
    }

    private var sourceID: SourceID? {
        guard model.capabilities.contains(.lyricsRead),
              case .paired = model.phase, let ref = player.lyricsRef else { return nil }
        return SourceID(
            pairing: model.pairingGeneration,
            account: model.lyricsAccountID,
            occurrence: player.queue.currentOccurrence?.id,
            ref: ref,
            refreshToken: manualRefresh
        )
    }

    var body: some View {
        let forceRefresh = manualRefresh != Self.initialToken
        NavigationStack {
            VStack(spacing: 0) {
                if let item = player.current {
                    VStack(spacing: 4) {
                        Text(item.title).font(.headline)
                        if !item.artist.isEmpty {
                            Text(item.artist)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .multilineTextAlignment(.center)
                    .padding([.horizontal, .bottom])
                    Divider()
                }

                if let sourceID, case let .paired(connection) = model.phase {
                    LyricsReader(
                        load: { refresh in
                            try await model.client.lyrics(ref: sourceID.ref, refresh: refresh, using: connection)
                        },
                        initialRefresh: forceRefresh,
                        canWrite: model.canWriteLibrary,
                        save: { offset in
                            guard self.sourceID == sourceID, model.canWriteLibrary else { throw CancellationError() }
                            let saved = try await model.client.setLyricsOffset(offset, ref: sourceID.ref, using: connection)
                            guard self.sourceID == sourceID else { throw CancellationError() }
                            return saved
                        },
                        seek: { seconds in
                            guard self.sourceID == sourceID else { return }
                            player.seek(to: seconds)
                        }
                    )
                    .id(sourceID)
                } else {
                    Group {
                        if player.current == nil {
                            Text("main.lyricsPanel.noTrack", tableName: "Station")
                        } else {
                            Text("native.lyrics.ineligible", tableName: "Station")
                        }
                    }
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle(StationMessages.main("nowPlaying.lyricsLabel"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if model.capabilities.contains(.lyricsRead), player.lyricsRef != nil {
                        Button {
                            manualRefresh = UUID()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .accessibilityLabel(StationMessages.native("lyrics.refresh"))
                    }
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: {
                        Text("shell.common.close", tableName: "Station")
                    }
                }
            }
        }
        .presentationDragIndicator(.visible)
    }

    private static let initialToken = UUID()

    init() {
        _manualRefresh = State(initialValue: Self.initialToken)
    }
}

private struct LyricsReader: View {
    private enum LoadState {
        case loading
        case document(LyricsDocument)
        case notFound
        case unavailable
        case failed
    }

    let load: (Bool) async throws -> LyricsDocument
    let initialRefresh: Bool
    let canWrite: Bool
    let save: (Int?) async throws -> Int?
    let seek: (Double) -> Void

    @State private var state = LoadState.loading
    @State private var attempt = 0

    var body: some View {
        Group {
            switch state {
            case .loading:
                ProgressView {
                    Text("main.lyricsPanel.loading", tableName: "Station")
                }
            case .unavailable:
                status("main.lyricsPanel.unavailable", canRetry: true)
            case .notFound:
                status("main.lyricsPanel.notFound")
            case .failed:
                status("main.lyricsPanel.error", canRetry: true)
            case let .document(document):
                if document.instrumental {
                    status("main.lyricsPanel.instrumental", credit: document.credit)
                } else if !document.displayLines.isEmpty {
                    TimedLyricsView(document: document, canWrite: canWrite, save: save, seek: seek)
                } else if let plain = document.plain, !plain.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            Text(plain)
                                .font(.title3)
                                .textSelection(.enabled)
                            LyricsCredit(credit: document.credit)
                        }
                        .frame(maxWidth: 560, alignment: .leading)
                        .frame(maxWidth: .infinity)
                        .padding(24)
                    }
                } else {
                    status("main.lyricsPanel.notFound", credit: document.credit)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: attempt) { await lookup() }
    }

    private func status(_ key: LocalizedStringKey, canRetry: Bool = false, credit: String? = nil) -> some View {
        VStack(spacing: 12) {
            Text(key, tableName: "Station")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if canRetry {
                Button {
                    state = .loading
                    attempt += 1
                } label: {
                    Text("main.lyricsPanel.retry", tableName: "Station")
                }
                .buttonStyle(.bordered)
            }
            LyricsCredit(credit: credit)
        }
        .padding()
    }

    private func lookup() async {
        let deadline = ContinuousClock.now + .seconds(60)
        var delay = Duration.milliseconds(750)
        var refreshNext = initialRefresh
        do {
            while ContinuousClock.now < deadline {
                try Task.checkCancellation()
                let document = try await load(refreshNext)
                refreshNext = false
                try Task.checkCancellation()
                switch document.status {
                case .ready:
                    state = .document(document)
                    if !document.enriching {
                        return
                    }
                    try await Task.sleep(until: min(deadline, ContinuousClock.now + .seconds(2)), clock: .continuous)
                case .notFound:
                    state = .notFound
                    return
                case .unavailable:
                    state = .unavailable
                    return
                case .pending:
                    try await Task.sleep(until: min(deadline, ContinuousClock.now + delay), clock: .continuous)
                    delay = .milliseconds(1500)
                }
            }
            try Task.checkCancellation()
            if case .loading = state {
                state = .unavailable
            }
        } catch {
            if !Task.isCancelled { state = .failed }
        }
    }
}

private struct TimedLyricsView: View {
    @Environment(PlayerModel.self) private var player
    private let design = DesignAppearance()

    @State var document: LyricsDocument
    let canWrite: Bool
    let save: (Int?) async throws -> Int?
    let seek: (Double) -> Void

    @State private var followsPlayback = true
    @State private var adjusting = false
    @State private var saving = false
    @State private var saveFailed = false

    private var canAdjust: Bool { canWrite && document.timingEditable }
    private var timingTrusted: Bool { document.timingTrusted(player.durationSec) }
    private var aligning: Bool { canAdjust && (adjusting || !timingTrusted) }

    var body: some View {
        TimelineView(.animation(paused: !player.isPlaying || design.effectiveReduceMotion)) { _ in
            let position = player.positionSec
            let active = aligning ? nil : document.activeLineIndex(at: position, mediaDuration: player.durationSec)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if document.enriching {
                            StatusTag(StationMessages.native("lyrics.enriching"), tone: .info, systemImage: "sparkles")
                        }
                        if !timingTrusted && !aligning {
                            Text("native.lyrics.timingUnavailable", tableName: "Station")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }

                        let lines = document.displayLines
                        ForEach(lines.indices, id: \.self) { index in
                            lyricRow(
                                line: lines[index],
                                at: index,
                                isActive: index == active,
                                position: position
                            )
                            .id(index)
                        }

                        if canAdjust && !aligning {
                            Button {
                                adjusting = true
                            } label: {
                                Text("main.lyricsPanel.adjust", tableName: "Station")
                            }
                            .buttonStyle(.bordered)
                            .disabled(saving)
                        }
                        LyricsCredit(credit: document.credit)
                    }
                    .frame(maxWidth: 560, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .padding(24)
                }
                .onScrollPhaseChange { _, phase in
                    if phase == .interacting { followsPlayback = false }
                }
                .onChange(of: active, initial: true) { previous, current in
                    guard followsPlayback, !aligning else { return }
                    center(current, in: proxy, animated: previous != current)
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
                        Button {
                            followsPlayback = true
                        } label: {
                            Label {
                                Text("native.lyrics.followPlayback", tableName: "Station")
                            } icon: {
                                Image(systemName: "location")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .padding(.vertical, 8)
                    }
                }
            }
        }
        .alert(Text("main.lyricsPanel.timingSaveFailed", tableName: "Station"), isPresented: $saveFailed) {
            Button(role: .cancel) {} label: {
                Text("shell.common.close", tableName: "Station")
            }
        }
    }

    private var calibrationControls: some View {
        VStack(spacing: 8) {
            Text(timingTrusted ? "main.lyricsPanel.adjustHint" : "main.lyricsPanel.alignHint", tableName: "Station")
                .font(.callout)
                .multilineTextAlignment(.center)
            HStack {
                if adjusting {
                    Button {
                        adjusting = false
                    } label: {
                        Text("main.lyricsPanel.cancelAdjust", tableName: "Station")
                    }
                }
                if document.offsetMs != nil {
                    Button {
                        saveOffset(nil)
                    } label: {
                        Text("main.lyricsPanel.resetTiming", tableName: "Station")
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
                saveFailed = true
            }
        }
    }

    @ViewBuilder
    private func lyricRow(line: DisplayLyricLine, at index: Int, isActive: Bool, position: Double) -> some View {
        let label = VStack(alignment: .leading, spacing: 2) {
            if let words = line.words, !words.isEmpty, isActive, !aligning, !design.effectiveReduceMotion {
                karaokeWordsView(words, position: position, isBackground: line.isBackground)
            } else {
                Text(line.text.isEmpty ? "♪" : line.text)
                    .font((line.isBackground ? Font.title3 : Font.title2).weight(isActive ? .bold : .medium))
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

    private func karaokeWordsView(_ words: [RichWordGroup], position: Double, isBackground: Bool) -> some View {
        let font: Font = (isBackground ? Font.title3 : Font.title2).weight(.bold)
        return WrappingWordRow(horizontalSpacing: 5, verticalSpacing: 4) {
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

    private func center(_ index: Int?, in proxy: ScrollViewProxy, animated: Bool) {
        withAnimation(animated && !design.effectiveReduceMotion ? .easeInOut(duration: 0.25) : nil) {
            proxy.scrollTo(index ?? 0, anchor: .center)
        }
    }
}

private struct WrappingWordRow: Layout {
    var horizontalSpacing: CGFloat = 5
    var verticalSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var width: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            width = max(width, x + size.width)
            x += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxWidth.isFinite ? maxWidth : width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

private struct LyricsCredit: View {
    let credit: String?

    var body: some View {
        if let credit {
            let name = switch credit {
            case "lrclib": "LRCLIB"
            case "netease": "NetEase"
            default: credit
            }
            let label = StationMessages.text(Message(catalogue: "main", key: "lyricsPanel.source", params: ["name": name]))
            if credit == "lrc.red", let url = URL(string: "https://lrc.red") {
                Link(label, destination: url).font(.caption)
            } else {
                Text(label).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
