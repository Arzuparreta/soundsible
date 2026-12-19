import AppIntents
import Foundation
import SoundsibleContract
import SoundsibleCore

@MainActor
final class SoundsibleAppBridge {
    static let shared = SoundsibleAppBridge()

    weak var appModel: AppModel?

    private init() {}

    func playMusic() async -> String {
        guard let model = appModel, case .paired = model.session.phase else {
            return StationMessages.native("siri.noActiveQueue")
        }
        if model.player.current != nil {
            model.player.resume()
            return model.player.current?.title ?? StationMessages.shell("common.play")
        }
        let tracks = model.collectionStore.collection?.items(in: .allTracks).items ?? []
        guard !tracks.isEmpty else {
            return StationMessages.native("siri.noActiveQueue")
        }
        do {
            try await model.player.playCollection(
                tracks,
                startingAt: 0,
                title: StationMessages.shell("nav.library")
            )
            return tracks[0].title
        } catch {
            Log.playback.error("Siri playMusic failed: \(error.localizedDescription, privacy: .public)")
            return error.localizedDescription
        }
    }

    func pausePlayback() async -> String {
        guard let model = appModel else { return StationMessages.native("siri.noActiveQueue") }
        model.player.pause()
        return StationMessages.native("siri.pauseTitle")
    }

    func resumePlayback() async -> String {
        guard let model = appModel else { return StationMessages.native("siri.noActiveQueue") }
        guard model.player.current != nil else {
            return await playMusic()
        }
        model.player.resume()
        return model.player.current?.title ?? StationMessages.native("siri.resumeTitle")
    }

    func skipNext() async -> String {
        guard let model = appModel, model.player.queue.upNext != nil else {
            return StationMessages.native("siri.noActiveQueue")
        }
        model.player.next()
        return model.player.current?.title ?? StationMessages.native("siri.skipTitle")
    }

    func startDjMode() async -> String {
        guard let model = appModel, case .paired = model.session.phase else {
            return StationMessages.native("siri.noActiveQueue")
        }
        let tracks = model.collectionStore.collection?.items(in: .radio).items ?? []
        let seeds = Array(tracks.prefix(5))
        guard !seeds.isEmpty else {
            return StationMessages.native("siri.noActiveQueue")
        }
        do {
            try await model.player.dj.start(tracks: seeds, label: StationMessages.native("nav.dj"))
            return StationMessages.native("siri.djTitle")
        } catch {
            Log.playback.error("Siri startDj failed: \(error.localizedDescription, privacy: .public)")
            return error.localizedDescription
        }
    }

    func playPlaylist(named name: String) async -> String {
        guard let model = appModel,
              case .paired = model.session.phase,
              let collection = model.collectionStore.collection else {
            return StationMessages.native("siri.noActiveQueue")
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let playlist = collection.playlists.first(where: {
            $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame
                || $0.name.localizedCaseInsensitiveContains(trimmed)
        }) else {
            return StationMessages.native("siri.noActiveQueue")
        }
        let tracks = collection.items(for: playlist.ref).items
        guard !tracks.isEmpty else {
            return StationMessages.native("siri.noActiveQueue")
        }
        do {
            try await model.player.playCollection(tracks, startingAt: 0, title: playlist.name)
            return playlist.name
        } catch {
            Log.playback.error("Siri playPlaylist failed: \(error.localizedDescription, privacy: .public)")
            return error.localizedDescription
        }
    }
}

nonisolated struct PlayMusicIntent: AppIntent {
    static let title: LocalizedStringResource = LocalizedStringResource("native.siri.playMusicTitle", table: "Station")
    static let openAppWhenRun = false

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = await SoundsibleAppBridge.shared.playMusic()
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

nonisolated struct PausePlaybackIntent: AppIntent {
    static let title: LocalizedStringResource = LocalizedStringResource("native.siri.pauseTitle", table: "Station")
    static let openAppWhenRun = false

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = await SoundsibleAppBridge.shared.pausePlayback()
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

nonisolated struct ResumePlaybackIntent: AppIntent {
    static let title: LocalizedStringResource = LocalizedStringResource("native.siri.resumeTitle", table: "Station")
    static let openAppWhenRun = false

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = await SoundsibleAppBridge.shared.resumePlayback()
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

nonisolated struct SkipNextIntent: AppIntent {
    static let title: LocalizedStringResource = LocalizedStringResource("native.siri.skipTitle", table: "Station")
    static let openAppWhenRun = false

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = await SoundsibleAppBridge.shared.skipNext()
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

nonisolated struct StartDjModeIntent: AppIntent {
    static let title: LocalizedStringResource = LocalizedStringResource("native.siri.djTitle", table: "Station")
    static let openAppWhenRun = false

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = await SoundsibleAppBridge.shared.startDjMode()
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

nonisolated struct PlayPlaylistIntent: AppIntent {
    static let title: LocalizedStringResource = LocalizedStringResource("native.siri.playlistTitle", table: "Station")
    static let openAppWhenRun = false

    @Parameter(title: LocalizedStringResource("native.siri.playlistTitle", table: "Station"))
    @MainActor var playlistName: String

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let name = await playlistName
        let message = await SoundsibleAppBridge.shared.playPlaylist(named: name)
        return .result(dialog: IntentDialog(stringLiteral: message))
    }
}

nonisolated struct SoundsibleShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PlayMusicIntent(),
            phrases: [
                "Play music on \(.applicationName)",
                "Play my library on \(.applicationName)",
            ],
            shortTitle: LocalizedStringResource("native.siri.playMusicTitle", table: "Station"),
            systemImageName: "play.fill"
        )
        AppShortcut(
            intent: PausePlaybackIntent(),
            phrases: [
                "Pause \(.applicationName)",
            ],
            shortTitle: LocalizedStringResource("native.siri.pauseTitle", table: "Station"),
            systemImageName: "pause.fill"
        )
        AppShortcut(
            intent: ResumePlaybackIntent(),
            phrases: [
                "Resume \(.applicationName)",
            ],
            shortTitle: LocalizedStringResource("native.siri.resumeTitle", table: "Station"),
            systemImageName: "playpause.fill"
        )
        AppShortcut(
            intent: SkipNextIntent(),
            phrases: [
                "Next track on \(.applicationName)",
                "Skip song on \(.applicationName)",
            ],
            shortTitle: LocalizedStringResource("native.siri.skipTitle", table: "Station"),
            systemImageName: "forward.fill"
        )
        AppShortcut(
            intent: StartDjModeIntent(),
            phrases: [
                "Start DJ mode on \(.applicationName)",
            ],
            shortTitle: LocalizedStringResource("native.siri.djTitle", table: "Station"),
            systemImageName: "wand.and.stars"
        )
    }
}
