import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI
@testable import Soundsible

/// Snapshot cases owned by the wave-3 player slice. Fixtures for them go in
/// `Snapshots/Fixtures/player/`.
extension SnapshotCatalog {
    @MainActor
    static let player: [SnapshotCase] = [
        SnapshotCase(name: "player-mini-playing") { PlayerSnapshot.mini(playing: true) },
        SnapshotCase(name: "player-mini-paused") { PlayerSnapshot.mini(playing: false) },
        SnapshotCase(name: "player-now-playing") {
            PlayerSnapshot.host(PlayerSnapshot.model()) { NowPlayingView() }
        },
        SnapshotCase(name: "player-queue") {
            PlayerSnapshot.host(PlayerSnapshot.model()) { NowPlayingView(initialPanel: .queue) }
        },
        SnapshotCase(name: "player-lyrics") {
            PlayerSnapshot.host(PlayerSnapshot.model()) {
                NowPlayingView(initialPanel: .lyrics)
                    .environment(\.lyricsPreview, PlayerSnapshot.lyrics)
            }
        },
        SnapshotCase(name: "player-dj") {
            PlayerSnapshot.host(PlayerSnapshot.model(dj: true)) { NowPlayingView() }
        },
    ]
}

/// Builds the app state the player cases render: a station that allows DJ and
/// remote control, the fixture tracks queued, and a running or stopped player.
@MainActor
private enum PlayerSnapshot {
    static func model(playing: Bool = true, dj: Bool = false) -> AppModel {
        let model = AppModel(tokenStore: InMemoryTokenStore())
        if let session = session {
            model.session.beginPairing(ServerConnection(baseURL: URL(string: "http://station.local")!, token: "snapshot"))
            model.session.adopt(.compatible(session))
        }
        let items = (try? Fixtures.tracks()) ?? []
        let player = model.player
        var queue = PlayQueue()
        queue.replaceContext(with: items, startingAt: 0, title: "Kind of Blue")
        player.queue = queue
        player.current = items.first
        player.isPlaying = playing
        player.positionSec = 96
        player.durationSec = items.first.map { Double($0.durationSec ?? 337) } ?? 337
        if dj { startDj(on: player, items: items) }
        return model
    }

    private static func startDj(on player: PlaybackController, items: [PlayableItem]) {
        var state = DjSessionState()
        state.isActive = true
        state.phase = .ready
        state.mixing = true
        _ = state.addSource(label: "Kind of Blue", tracks: items)
        _ = state.addSource(label: "Late night jazz", tracks: Array(items.suffix(3)))
        let reasons = [nil, "Same key, 2 BPM apart", "Warm bridge from the last pick", "Shared players and era", "Slower, same mood"]
        state.route = items.enumerated().map { index, item in
            DjRouteEntry(
                queueID: "route-\(index)",
                item: item,
                kind: index == 2 ? .bridge : .generated,
                reason: reasons[index % reasons.count]
            )
        }
        state.currentQueueID = state.route.first?.queueID
        player.dj.session = state
    }

    static var session: SessionResponse? {
        guard let url = Bundle(for: SnapshotTests.self).url(forResource: "player-session", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SessionResponse.self, from: data)
    }

    static var lyrics: LyricsDocument {
        let lines = [
            "Blue and green, the quiet hour",
            "A slow light on the water",
            "Nothing here is hurried now",
            "Every note finds its own way home",
            "Hold the sound a little longer",
            "Let the evening settle in",
            "Blue in green, and then the dark",
        ]
        return LyricsDocument(LyricsReadResponse(
            status: .ready,
            lines: lines.enumerated().map { LyricsReadLine(time: Double($0.offset) * 24, text: $0.element) },
            instrumental: false,
            credit: "lrclib",
            timingSafe: true,
            syncedDuration: 337
        ))
    }

    /// The renderer's window clips the frame by the top safe area, so the
    /// dock would be cut off without this.
    private static let bottomInset: CGFloat = 70

    static func host<Content: View>(_ model: AppModel, @ViewBuilder content: () -> Content) -> AnyView {
        AnyView(
            content()
                .environment(model)
                .environment(model.player)
                .environment(model.offline)
                .environment(model.preferences)
                .environment(model.stationSettings)
                .environment(model.haptics)
                .padding(.bottom, bottomInset)
                .soundsibleTheme()
        )
    }

    static func mini(playing: Bool) -> AnyView {
        host(model(playing: playing)) {
            ZStack(alignment: .bottom) {
                Color.clear
                MiniPlayerBar(onTap: {}, onConnect: {})
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 1))
                    .padding(.horizontal, 12)
                    .padding(.bottom, 96)
            }
        }
    }
}
