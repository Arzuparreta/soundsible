import SoundsibleContract
import SoundsibleCore
import SwiftUI

struct NowPlayingLyricsView: View {
    @Environment(AppModel.self) private var model
    @Environment(PlayerModel.self) private var player
    @Environment(\.dismiss) private var dismiss

    private struct SourceID: Hashable {
        let pairing: UUID
        let account: String?
        let occurrence: UUID?
        let ref: Ref
    }

    private var sourceID: SourceID? {
        guard model.capabilities.contains(.lyricsRead),
              case .paired = model.phase, let ref = player.lyricsRef else { return nil }
        return SourceID(
            pairing: model.pairingGeneration, account: model.lyricsAccountID,
            occurrence: player.queue.currentOccurrence?.id, ref: ref
        )
    }

    var body: some View {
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
                        load: { try await model.client.lyrics(ref: sourceID.ref, using: connection) },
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
                    // A change in playback or station replaces both the visible
                    // document and the task that was reading it.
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
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: {
                        Text("shell.common.close", tableName: "Station")
                    }
                }
            }
        }
        .presentationDragIndicator(.visible)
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

    let load: () async throws -> LyricsDocument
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
            case .document(let document):
                if document.instrumental {
                    status("main.lyricsPanel.instrumental", credit: document.credit)
                } else if !document.lines.isEmpty {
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
        do {
            while ContinuousClock.now < deadline {
                try Task.checkCancellation()
                let document = try await load()
                try Task.checkCancellation()
                switch document.status {
                case .ready:
                    state = .document(document)
                    return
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
            state = .unavailable
        } catch {
            if !Task.isCancelled { state = .failed }
        }
    }
}

private struct TimedLyricsView: View {
    @Environment(PlayerModel.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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

    private var activeLine: Int? {
        guard !aligning else { return nil }
        return document.activeLineIndex(at: player.positionSec, mediaDuration: player.durationSec)
    }

    var body: some View {
        let active = activeLine
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if !timingTrusted && !aligning {
                        Text("native.lyrics.timingUnavailable", tableName: "Station")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(document.lines.indices, id: \.self) { index in
                        lyricLine(at: index, isActive: index == active)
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
                if follows && !aligning { center(activeLine, in: proxy, animated: true) }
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
        .alert(Text("main.lyricsPanel.timingSaveFailed", tableName: "Station"), isPresented: $saveFailed) {
            Button(role: .cancel) { } label: {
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
    private func lyricLine(at index: Int, isActive: Bool) -> some View {
        let lyric = document.lines[index]
        let label = Text(lyric.text.isEmpty ? "♪" : lyric.text)
            .font(.title2.weight(isActive ? .bold : .medium))
            .foregroundStyle(isActive ? Color.primary : Color.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(minHeight: 44, alignment: .leading)

        if aligning || timingTrusted {
            Button {
                if aligning {
                    let offset = LyricsTimingPolicy.lyricCalibrationOffset(position: player.positionSec, lineTime: lyric.time)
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
        withAnimation(animated && !reduceMotion ? .easeInOut(duration: 0.25) : nil) {
            proxy.scrollTo(index ?? 0, anchor: .center)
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
                Link(label, destination: url)
                    .font(.caption)
            } else {
                Text(label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
