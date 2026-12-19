import AppIntents
import Foundation

// Every action Siri and the Shortcuts app can run. The ones that start or
// change what sounds adopt `AudioPlaybackIntent`: the system then runs them
// in the background, lets the app activate its audio session there, and keeps
// its own dialogue from talking over the music. The work itself is in
// `SiriActions`; these types only describe the actions and their parameters.
//
// Parameters are main-actor properties because their wrapper is a class the
// nonisolated intent cannot hold otherwise; `perform` awaits them.

nonisolated private func answer(_ message: String) -> some IntentResult & ProvidesDialog {
    .result(dialog: IntentDialog(stringLiteral: message))
}

// MARK: - Starting music

nonisolated struct PlayPlaylistIntent: AudioPlaybackIntent {
    static let title = LocalizedStringResource("native.siri.playPlaylist", table: "Station")

    @Parameter(title: LocalizedStringResource("native.siri.entity.playlist", table: "Station"))
    @MainActor var playlist: PlaylistEntity

    @Parameter(title: LocalizedStringResource("native.siri.param.shuffle", table: "Station"), default: false)
    @MainActor var shuffle: Bool

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let id = await playlist.id
        let shuffled = await shuffle
        return answer(await SiriActions.shared.playPlaylist(id: id, shuffled: shuffled))
    }
}

nonisolated struct PlayArtistIntent: AudioPlaybackIntent {
    static let title = LocalizedStringResource("native.siri.playArtist", table: "Station")

    @Parameter(title: LocalizedStringResource("native.siri.entity.artist", table: "Station"))
    @MainActor var artist: ArtistEntity

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let id = await artist.id
        return answer(await SiriActions.shared.playArtist(id: id))
    }
}

nonisolated struct PlayAlbumIntent: AudioPlaybackIntent {
    static let title = LocalizedStringResource("native.siri.playAlbum", table: "Station")

    @Parameter(title: LocalizedStringResource("native.siri.entity.album", table: "Station"))
    @MainActor var album: AlbumEntity

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let id = await album.id
        return answer(await SiriActions.shared.playAlbum(id: id))
    }
}

nonisolated struct PlayShelfIntent: AudioPlaybackIntent {
    static let title = LocalizedStringResource("native.siri.playShelf", table: "Station")

    @Parameter(title: LocalizedStringResource("native.siri.shelf.type", table: "Station"))
    @MainActor var shelf: LibraryShelf

    @Parameter(title: LocalizedStringResource("native.siri.param.shuffle", table: "Station"), default: true)
    @MainActor var shuffle: Bool

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let chosen = await shelf
        let shuffled = await shuffle
        return answer(await SiriActions.shared.playShelf(chosen, shuffled: shuffled))
    }
}

nonisolated struct ContinueListeningIntent: AudioPlaybackIntent {
    static let title = LocalizedStringResource("native.siri.continue", table: "Station")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        answer(await SiriActions.shared.continueListening())
    }
}

nonisolated struct PlayLatestEpisodeIntent: AudioPlaybackIntent {
    static let title = LocalizedStringResource("native.siri.latestEpisode", table: "Station")

    @Parameter(title: LocalizedStringResource("native.siri.entity.show", table: "Station"))
    @MainActor var show: PodcastShowEntity

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let id = await show.id
        return answer(await SiriActions.shared.playLatestEpisode(showID: id))
    }
}

nonisolated struct SearchAndPlayIntent: AudioPlaybackIntent {
    static let title = LocalizedStringResource("native.siri.search", table: "Station")

    @Parameter(
        title: LocalizedStringResource("native.siri.param.query", table: "Station"),
        requestValueDialog: IntentDialog(LocalizedStringResource("native.siri.askQuery", table: "Station"))
    )
    @MainActor var query: String

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let text = await query
        return answer(await SiriActions.shared.searchAndPlay(text))
    }
}

nonisolated struct StartRadioIntent: AudioPlaybackIntent {
    static let title = LocalizedStringResource("native.siri.radio", table: "Station")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        answer(await SiriActions.shared.startRadio())
    }
}

nonisolated struct StartDjIntent: AudioPlaybackIntent {
    static let title = LocalizedStringResource("native.siri.dj", table: "Station")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        answer(await SiriActions.shared.startDj())
    }
}

// MARK: - The song that is playing

nonisolated struct FavouriteCurrentSongIntent: AppIntent {
    static let title = LocalizedStringResource("native.siri.favourite", table: "Station")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        answer(await SiriActions.shared.favouriteCurrent())
    }
}

nonisolated struct AddCurrentSongToPlaylistIntent: AppIntent {
    static let title = LocalizedStringResource("native.siri.addToPlaylist", table: "Station")

    @Parameter(title: LocalizedStringResource("native.siri.entity.playlist", table: "Station"))
    @MainActor var playlist: PlaylistEntity

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let id = await playlist.id
        return answer(await SiriActions.shared.addCurrent(toPlaylist: id))
    }
}

// MARK: - Transport
//
// Siri already sends "pause", "next song" and "go back" to whatever is
// playing through the remote commands. These exist for the Shortcuts app,
// where an automation needs them as steps.

nonisolated struct PausePlaybackIntent: AudioPlaybackIntent {
    static let title = LocalizedStringResource("native.siri.pause", table: "Station")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        answer(await SiriActions.shared.pause())
    }
}

nonisolated struct NextTrackIntent: AudioPlaybackIntent {
    static let title = LocalizedStringResource("native.siri.next", table: "Station")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        answer(await SiriActions.shared.skip(forward: true))
    }
}

nonisolated struct PreviousTrackIntent: AudioPlaybackIntent {
    static let title = LocalizedStringResource("native.siri.previous", table: "Station")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        answer(await SiriActions.shared.skip(forward: false))
    }
}

nonisolated struct SetShuffleIntent: AudioPlaybackIntent {
    static let title = LocalizedStringResource("native.siri.shuffle", table: "Station")

    @Parameter(title: LocalizedStringResource("native.siri.param.shuffle", table: "Station"), default: true)
    @MainActor var enabled: Bool

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let shuffled = await enabled
        return answer(await SiriActions.shared.setShuffle(shuffled))
    }
}

nonisolated struct SleepTimerIntent: AppIntent {
    static let title = LocalizedStringResource("native.siri.sleep", table: "Station")

    @Parameter(title: LocalizedStringResource("native.siri.param.minutes", table: "Station"), default: 30)
    @MainActor var minutes: Int

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let value = await minutes
        return answer(await SiriActions.shared.sleep(minutes: value))
    }
}
