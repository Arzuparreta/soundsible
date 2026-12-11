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
                    TimedLyricsView(document: document, seek: seek)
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

    let document: LyricsDocument
    let seek: (Double) -> Void

    @State private var followsPlayback = true

    private var activeLine: Int? {
        document.activeLineIndex(at: player.positionSec, mediaDuration: player.durationSec)
    }

    var body: some View {
        let active = activeLine
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if document.seekTime(forLineAt: 0, mediaDuration: player.durationSec) == nil {
                        Text("native.lyrics.timingUnavailable", tableName: "Station")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(document.lines.indices, id: \.self) { index in
                        lyricLine(at: index, isActive: index == active)
                            .id(index)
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
                guard followsPlayback else { return }
                center(current, in: proxy, animated: previous != current)
            }
            .onChange(of: followsPlayback) { _, follows in
                if follows { center(activeLine, in: proxy, animated: true) }
            }
            .safeAreaInset(edge: .bottom) {
                if !followsPlayback,
                   document.seekTime(forLineAt: 0, mediaDuration: player.durationSec) != nil {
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

    @ViewBuilder
    private func lyricLine(at index: Int, isActive: Bool) -> some View {
        let lyric = document.lines[index]
        let label = Text(lyric.text.isEmpty ? "♪" : lyric.text)
            .font(.title2.weight(isActive ? .bold : .medium))
            .foregroundStyle(isActive ? Color.primary : Color.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(minHeight: 44, alignment: .leading)

        if document.seekTime(forLineAt: index, mediaDuration: player.durationSec) != nil {
            Button {
                guard let target = document.seekTime(forLineAt: index, mediaDuration: player.durationSec) else { return }
                followsPlayback = true
                seek(target)
            } label: {
                label.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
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
