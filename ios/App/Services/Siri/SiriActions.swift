import Foundation
import SoundsibleContract
import SoundsibleCore

/// What Siri and Shortcuts can ask the app to do, executed against the same
/// stores and player the screens use.
///
/// Each action returns the sentence Siri says back. It is short on purpose:
/// most of these run in a car, where Siri speaks the answer and nobody reads
/// it. Failures answer in the same voice instead of throwing, and never tell
/// the listener to pick up the phone.
@MainActor
final class SiriActions {
    static let shared = SiriActions()

    /// Set once, when the process builds its model (`SoundsibleApp.init`).
    weak var app: AppModel?

    /// How long a request may wait on the station before it falls back to
    /// what the phone holds. Siri gives up on a silent app after a few seconds.
    private static let stationDeadline: Double = 6

    private init() {}

    // MARK: - Starting music

    func playPlaylist(id: String, shuffled: Bool) async -> String {
        guard let app = await readyApp() else { return Self.notPaired }
        guard let collection = app.collectionStore.collection,
              let playlist = collection.playlist(ref: id) else {
            return Self.say("siri.notFound")
        }
        return await play(collection.items(for: playlist.ref).items, title: playlist.name, shuffled: shuffled, in: app)
    }

    func playArtist(id: String) async -> String {
        guard let app = await readyApp() else { return Self.notPaired }
        guard let collection = app.collectionStore.collection else { return Self.say("siri.notFound") }
        let response = collection.items(for: id)
        return await play(response.items, title: response.title ?? "", shuffled: true, in: app)
    }

    func playAlbum(id: String) async -> String {
        guard let app = await readyApp() else { return Self.notPaired }
        guard let collection = app.collectionStore.collection else { return Self.say("siri.notFound") }
        let response = collection.items(for: id)
        return await play(response.items, title: response.title ?? "", shuffled: false, in: app)
    }

    func playShelf(_ shelf: LibraryShelf, shuffled: Bool) async -> String {
        guard let app = await readyApp() else { return Self.notPaired }
        guard let collection = app.collectionStore.collection else { return Self.say("siri.nothingToPlay") }
        let songs = collection.items(in: .allTracks).items
        let items: [PlayableItem]
        let title: String
        switch shelf {
        case .favourites:
            items = collection.items(in: .favourites).items
            title = StationMessages.shell("nav.favourites")
        case .library:
            items = songs
            title = StationMessages.shell("nav.library")
        case .downloads:
            items = songs.filter { app.offline.isAvailableOffline($0) }
            title = StationMessages.main("library.downloads")
        }
        return await play(items, title: title, shuffled: shuffled || shelf == .library, in: app)
    }

    /// "Keep listening": the paused queue, then another device's session,
    /// then the account's last track, then the downloads.
    func continueListening() async -> String {
        guard let app = await readyApp() else { return Self.notPaired }
        let player = app.player
        if let current = player.current {
            if !player.isPlaying { player.resume() }
            return Self.say("siri.nowPlaying", ["title": current.title])
        }
        let client = app.client
        if let station = player.connection,
           let state = await Self.withinDeadline({ try await client.recentPlayback(using: station) }) ?? nil,
           let collection = app.collectionStore.collection,
           let item = collection.items(for: "recently-played", resume: state).items.first, item.isPlayable {
            do {
                try await player.playCollection([item], startingAt: 0, title: item.title, from: state.positionSec)
                return Self.say("siri.nowPlaying", ["title": item.title])
            } catch {
                Log.playback.error("Siri resume failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        if let collection = app.collectionStore.collection {
            let favourites = collection.items(in: .favourites).items
            let pool = favourites.isEmpty ? collection.items(in: .allTracks).items : favourites
            let reachable = player.connection != nil && app.session.stationFailure == nil
            let candidates = reachable ? pool : pool.filter { app.offline.isAvailableOffline($0) }
            if !candidates.isEmpty {
                return await play(candidates, title: StationMessages.shell("nav.favourites"), shuffled: true, in: app)
            }
        }
        return Self.say("siri.nothingToPlay")
    }

    func playLatestEpisode(showID: String) async -> String {
        guard let app = await readyApp() else { return Self.notPaired }
        let client = app.client
        guard let page = await Self.withinDeadline({ try await client.page(ref: showID) }) else {
            return Self.say("siri.stationUnreachable")
        }
        for section in page.sections {
            guard let index = section.cards.firstIndex(where: { $0.playbackItem(podcastShow: page.show) != nil }) else {
                continue
            }
            let card = section.cards[index]
            do {
                try await app.player.play(cards: section.cards, startingAt: index, title: page.title, podcastShow: page.show)
                return Self.say("siri.nowPlaying", ["title": card.title])
            } catch {
                Log.playback.error("Siri episode failed: \(error.localizedDescription, privacy: .public)")
                return Self.say("siri.playbackFailed")
            }
        }
        return Self.say("siri.nothingToPlay")
    }

    /// Searches the way the Search screen does, so the station decides what
    /// matches; out of reach, the downloaded songs are searched instead.
    func searchAndPlay(_ query: String) async -> String {
        guard let app = await readyApp() else { return Self.notPaired }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Self.say("siri.notFound") }
        let client = app.client
        if let page = await Self.withinDeadline({ try await client.searchPage(trimmed) }) {
            for section in page.sections {
                guard let index = section.cards.firstIndex(where: { $0.playbackItem != nil }) else { continue }
                let card = section.cards[index]
                do {
                    try await app.player.play(cards: section.cards, startingAt: index, title: trimmed)
                    return Self.say("siri.nowPlaying", ["title": card.title])
                } catch {
                    Log.playback.error("Siri search playback failed: \(error.localizedDescription, privacy: .public)")
                    return Self.say("siri.playbackFailed")
                }
            }
            return Self.say("siri.notFound")
        }
        let offline = (app.collectionStore.collection?.items(in: .allTracks).items ?? [])
            .filter { app.offline.isAvailableOffline($0) }
        let candidates = offline.map { SpokenNameMatch.Candidate(id: $0.id, name: $0.title, detail: $0.artist) }
        guard let match = SpokenNameMatch.best(trimmed, in: candidates),
              let index = offline.firstIndex(where: { $0.id == match }) else {
            return Self.say("siri.stationUnreachable")
        }
        return await play(offline, startingAt: index, title: trimmed, in: app)
    }

    /// A Radio from what is playing, or from a favourite when nothing is.
    func startRadio() async -> String {
        guard let app = await readyApp() else { return Self.notPaired }
        let seed = app.player.current?.radioRef != nil
            ? app.player.current
            : app.collectionStore.collection?.items(in: .favourites).items.filter { $0.radioRef != nil }.randomElement()
        guard let seed else { return Self.say("siri.nothingToPlay") }
        do {
            try await app.player.radio.start(from: seed)
            return Self.say("siri.radioStarted", ["title": seed.title])
        } catch {
            Log.playback.error("Siri radio failed: \(error.localizedDescription, privacy: .public)")
            return Self.say("siri.stationUnreachable")
        }
    }

    func startDj() async -> String {
        guard let app = await readyApp() else { return Self.notPaired }
        await app.ensureSessionRefreshed()
        guard app.session.capabilities.contains(.dj) else { return Self.say("siri.unavailable") }
        guard let collection = app.collectionStore.collection else { return Self.say("siri.nothingToPlay") }
        let favourites = collection.items(in: .favourites).items
        let source = favourites.isEmpty ? collection.items(in: .allTracks).items : favourites
        let seeds = Array(source.filter(\.isPlayable).shuffled().prefix(50))
        guard !seeds.isEmpty else { return Self.say("siri.nothingToPlay") }
        do {
            try await app.player.dj.start(tracks: seeds, label: StationMessages.shell("nav.favourites"))
            return Self.say("siri.djStarted")
        } catch {
            Log.dj.error("Siri DJ failed: \(error.localizedDescription, privacy: .public)")
            return Self.say("siri.stationUnreachable")
        }
    }

    // MARK: - The song that is playing

    func favouriteCurrent() async -> String {
        guard let app = await readyApp() else { return Self.notPaired }
        guard let item = app.player.current else { return Self.say("siri.nothingPlaying") }
        if let refusal = await libraryWriteRefusal(in: app) { return refusal }
        let store = app.collectionStore
        guard let ref = store.collection?.itemRef(for: item) else { return Self.say("siri.unavailable") }
        let actions = store.collectionActions(for: ref, declared: [], keys: item.collectionKeys ?? [], favouriteCanSave: true)
        if actions.contains(.unfavourite) { return Self.say("siri.alreadyFavourite", ["title": item.title]) }
        guard actions.contains(.favourite) else { return Self.say("siri.unavailable") }
        do {
            try await store.perform(.favourite, CommandRequest(ref: ref))
            return Self.say("siri.favourited", ["title": item.title])
        } catch {
            Log.playback.error("Siri favourite failed: \(error.localizedDescription, privacy: .public)")
            return Self.say("siri.stationUnreachable")
        }
    }

    func addCurrent(toPlaylist id: String) async -> String {
        guard let app = await readyApp() else { return Self.notPaired }
        guard let item = app.player.current else { return Self.say("siri.nothingPlaying") }
        if let refusal = await libraryWriteRefusal(in: app) { return refusal }
        let store = app.collectionStore
        guard let collection = store.collection,
              let playlist = collection.playlist(ref: id),
              let ref = collection.itemRef(for: item) else { return Self.say("siri.unavailable") }
        let actions = store.collectionActions(for: ref, declared: [], keys: item.collectionKeys ?? [])
        guard actions.contains(.addToPlaylist) else { return Self.say("siri.unavailable") }
        do {
            try await store.perform(.addToPlaylist, CommandRequest(ref: ref, playlist: playlist.ref))
            return Self.say("siri.addedToPlaylist", ["title": item.title, "playlist": playlist.name])
        } catch {
            Log.playback.error("Siri add to playlist failed: \(error.localizedDescription, privacy: .public)")
            return Self.say("siri.stationUnreachable")
        }
    }

    // MARK: - Transport

    func pause() async -> String {
        guard let app = await readyApp() else { return Self.notPaired }
        guard app.player.current != nil else { return Self.say("siri.nothingPlaying") }
        app.player.pause()
        return Self.say("siri.paused")
    }

    func skip(forward: Bool) async -> String {
        guard let app = await readyApp() else { return Self.notPaired }
        let player = app.player
        guard player.current != nil else { return Self.say("siri.nothingPlaying") }
        if forward {
            guard player.queue.upNext != nil else { return Self.say("siri.endOfQueue") }
            player.next()
        } else {
            player.previous()
        }
        return Self.say("siri.nowPlaying", ["title": player.current?.title ?? ""])
    }

    func setShuffle(_ shuffled: Bool) async -> String {
        guard let app = await readyApp() else { return Self.notPaired }
        guard app.player.current != nil else { return Self.say("siri.nothingPlaying") }
        app.player.setShuffled(shuffled)
        return Self.say(shuffled ? "siri.shuffleOn" : "siri.shuffleOff")
    }

    func sleep(minutes: Int) async -> String {
        guard let app = await readyApp() else { return Self.notPaired }
        guard app.player.current != nil else { return Self.say("siri.nothingPlaying") }
        let bounded = max(1, min(180, minutes))
        app.player.sleepTimer.start(minutes: bounded)
        return Self.say("siri.sleepSet", ["minutes": String(bounded)])
    }

    // MARK: - Support

    /// Why a change to the library cannot happen, said before anything else
    /// is looked up: a pairing without `library:write` hides the same
    /// controls in the app.
    private func libraryWriteRefusal(in app: AppModel) async -> String? {
        await app.ensureSessionRefreshed()
        if app.session.stationSession == nil || app.session.stationFailure != nil {
            return Self.say("siri.stationUnreachable")
        }
        return app.session.canWriteLibrary ? nil : Self.say("siri.readOnly")
    }

    private func readyApp() async -> AppModel? {
        guard let app else { return nil }
        await app.ensurePrepared()
        guard case .paired = app.session.phase else { return nil }
        return app
    }

    private func play(
        _ items: [PlayableItem], startingAt index: Int? = nil, title: String, shuffled: Bool = false, in app: AppModel
    ) async -> String {
        let playable = items.filter(\.isPlayable)
        guard !playable.isEmpty else { return Self.say("siri.nothingToPlay") }
        // Out of reach of the station only the offline copies can sound.
        let reachable = app.player.connection != nil && app.session.stationFailure == nil
        let start: Int
        if let index, playable.indices.contains(index) {
            start = index
        } else if shuffled {
            let offline = playable.indices.filter { app.offline.isAvailableOffline(playable[$0]) }
            start = (reachable ? Array(playable.indices) : offline).randomElement() ?? 0
        } else {
            start = reachable ? 0 : playable.firstIndex(where: app.offline.isAvailableOffline) ?? 0
        }
        do {
            try await app.player.playCollection(playable, startingAt: start, title: title, shuffled: shuffled)
            guard app.player.current != nil else { return Self.say("siri.playbackFailed") }
            return Self.say("siri.playingCollection", ["title": title.isEmpty ? playable[start].title : title])
        } catch {
            Log.playback.error("Siri playback failed: \(error.localizedDescription, privacy: .public)")
            return reachable ? Self.say("siri.playbackFailed") : Self.say("siri.stationUnreachable")
        }
    }

    private static var notPaired: String { say("siri.notPaired") }

    private static func say(_ key: String, _ params: [String: String] = [:]) -> String {
        StationMessages.native(key, params: params)
    }

    /// The operation's value, or nil when it fails or outlasts the deadline.
    private static func withinDeadline<T: Sendable>(
        _ operation: @escaping @Sendable () async throws -> T
    ) async -> T? {
        let deadline = stationDeadline
        return await withTaskGroup(of: T?.self) { group in
            group.addTask { try? await operation() }
            group.addTask {
                try? await Task.sleep(for: .seconds(deadline))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}
