import AVFoundation
import Foundation
import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign

/// The Program and the decks: what plays, in which order, and the transport
/// that moves through it.
///
/// Everything else a playing device does is a collaborator that owns its own
/// state: `radio` and `autoplay` extend the Program, `dj` plans and mixes a
/// route, `remote` controls another device, `presence` publishes this device
/// and executes commands sent to it, `podcast` keeps episode progress,
/// `loudness` levels volume, `listening` reports listening events and
/// `sleepTimer` stops playback later.
@MainActor
@Observable
final class PlaybackController {
    var current: PlayableItem?
    var isPlaying = false
    var positionSec: Double = 0
    var durationSec: Double?
    /// Why the current track stopped, shown under its title until something else plays.
    var playbackError: String?
    var queue = PlayQueue()
    var retryMediaAccess = false

    let decks = DualDeckPlayer()
    let offline: OfflineStore
    let preferences: PreferencesStore

    let media: MediaResolver
    let upcoming: UpcomingQueue
    let driver: DeckDriver
    let system: SystemMediaControls
    let crossfader: Crossfader
    let radio: RadioProgram
    let autoplay: AutoplayProgram
    let dj: DjController
    let remote: RemoteControlController
    let presence: DevicePresence
    let podcast: PodcastProgressTracker
    let loudness: LoudnessController
    let listening: ListeningReporter
    let sleepTimer: SleepTimer

    private(set) var connection: ServerConnection?
    private(set) var client: SoundsibleClient?
    private(set) var artworkService: ArtworkService?
    private(set) var socket: StationSocket?

    @ObservationIgnored private var collectionProvider: (() -> SyncCollection?)?
    /// The page or Radio playback a listener asked for while its media access loads.
    @ObservationIgnored var pendingPagePlayback: UUID?

    init(offline: OfflineStore, preferences: PreferencesStore = PreferencesStore()) {
        self.offline = offline
        self.preferences = preferences
        self.media = MediaResolver(offline: offline)
        self.upcoming = UpcomingQueue()
        self.driver = DeckDriver()
        self.system = SystemMediaControls()
        self.crossfader = Crossfader()
        self.radio = RadioProgram()
        self.autoplay = AutoplayProgram()
        self.dj = DjController()
        self.remote = RemoteControlController()
        self.presence = DevicePresence()
        self.podcast = PodcastProgressTracker()
        self.loudness = LoudnessController()
        self.listening = ListeningReporter()
        self.sleepTimer = SleepTimer()

        upcoming.bind(to: self)
        driver.bind(to: self)
        system.bind(to: self)
        crossfader.bind(to: self)
        radio.bind(to: self)
        autoplay.bind(to: self)
        dj.bind(to: self)
        dj.route.bind(to: self)
        dj.seams.bind(to: self)
        remote.bind(to: self)
        presence.bind(to: self)
        podcast.bind(to: self)
        loudness.bind(to: self)
        listening.bind(to: self)
        sleepTimer.onExpire = { [weak self] in self?.pause() }

        system.commands.updateSkipIntervals(
            back: preferences.podcastSkipBackSec,
            forward: preferences.podcastSkipForwardSec
        )
        listening.wire(decks)
        crossfader.wire(decks)
        driver.wire(decks)
        system.wire()
    }

    // MARK: - Derived State

    var crossfadeSeconds: Double {
        get { preferences.crossfadeSeconds }
        set {
            preferences.crossfadeSeconds = max(0, min(12, newValue))
            queueDidChange()
        }
    }

    var repeatMode: RepeatMode {
        get { queue.repeatMode }
        set {
            queue.repeatMode = newValue
            queueDidChange()
        }
    }

    var isShuffled: Bool { queue.isShuffled }
    var isPodcast: Bool { current?.kind == "podcast_episode" }
    var collection: SyncCollection? { collectionProvider?() }

    var effectivePlaybackSpeed: Double {
        isPodcast ? preferences.podcastSpeed : preferences.musicSpeed
    }

    var hasActiveMiniPlayer: Bool {
        remote.isControllingRemote ? remote.hasRemotePlayback : current != nil
    }

    func isCurrent(_ item: PlayableItem) -> Bool {
        guard let current else { return false }
        if current.id == item.id { return true }
        if let currentTrackID = current.trackID, let candidate = item.trackID, currentTrackID == candidate {
            return true
        }
        return false
    }

    var lyricsRef: Ref? {
        guard let current, !isPodcast, let path = media.path(for: current) else { return nil }
        let ref = String(path.dropFirst(MediaAccess.prefix.count))
        guard ref.hasPrefix("item:") || ref.hasPrefix("file:") || ref.hasPrefix("catalog_track:") else { return nil }
        return ref
    }

    func artworkSeed(for path: MediaPath) async -> SRGBColor? {
        await artworkService?.seed(for: path, tier: .thumbnail)
    }

    // MARK: - Station Lifecycle

    func configureCollectionProvider(_ provider: @escaping () -> SyncCollection?) {
        collectionProvider = provider
    }

    /// Point the player at a station once pairing or authentication succeeds.
    func attach(
        connection: ServerConnection,
        client: SoundsibleClient,
        artworkService: ArtworkService,
        socket: StationSocket
    ) {
        listening.configure(account: nil)
        if let previous = self.connection {
            autoplay.configure(supported: false)
            if previous != connection { stop() }
        }
        self.connection = connection
        self.client = client
        self.artworkService = artworkService
        self.socket = socket
        media.client = client
        podcast.attach(to: connection)
        presence.resetForStation()
        media.forgetAccess()
        retryMediaAccess = false
        presence.announce()
    }

    /// Updates credentials seamlessly after in-place token rotation (`changePassword`),
    /// preserving active playback, queue, and podcast progress ownership.
    func rotateConnection(
        _ updated: ServerConnection,
        artworkService: ArtworkService,
        socket: StationSocket
    ) {
        podcast.rotate(to: updated)
        self.connection = updated
        self.artworkService = artworkService
        self.socket = socket
        media.update(nil)
        presence.announce()
    }

    func detach() {
        listening.configure(account: nil)
        remote.setEnabled(false)
        autoplay.configure(supported: false)
        dj.reset()
        remote.reset()
        stop()
        system.deactivateSession()
        connection = nil
        podcast.detach()
        client = nil
        media.client = nil
        media.update(nil)
        artworkService = nil
        socket = nil
    }

    // MARK: - Starting Playback

    func play(
        items: [PlayableItem],
        startingAt index: Int,
        title: String? = nil,
        from positionSec: Double? = nil,
        shuffled: Bool = false,
        listeningSource: String? = nil,
        autoplayStartPaused: Bool = false
    ) {
        pendingPagePlayback = nil
        guard items.indices.contains(index), items[index].isPlayable else { return }
        dj.stopSilentlyIfActive()
        radio.clear()
        autoplay.reset()
        let playableIndex = items.prefix(index).filter(\.isPlayable).count
        queue.replaceContext(with: items, startingAt: playableIndex, title: title, shuffled: shuffled)
        listening.select(queue.currentOccurrence, source: listeningSource)
        startCurrent(from: positionSec, autoPause: autoplayStartPaused)
    }

    func play(cards: [Card], startingAt index: Int, title: String?, podcastShow: ShowDetails? = nil) async throws {
        guard cards.indices.contains(index), cards[index].playbackItem != nil else { return }
        let items = cards.compactMap { $0.playbackItem(podcastShow: podcastShow) }
        let occurrence = cards[..<index].count { $0.playable != nil }
        try await playCollection(items, startingAt: occurrence, title: title)
    }

    func playCollection(
        _ items: [PlayableItem],
        startingAt index: Int,
        title: String? = nil,
        from positionSec: Double? = nil,
        shuffled: Bool = false,
        listeningSource: String? = nil
    ) async throws {
        guard items.indices.contains(index), let client else { return }
        let intent = UUID()
        pendingPagePlayback = intent
        defer { if pendingPagePlayback == intent { pendingPagePlayback = nil } }
        let resolvedItems = await media.resolve(items)
        guard !Task.isCancelled, pendingPagePlayback == intent else { return }
        if !offline.isAvailableOffline(resolvedItems[index]) {
            let access = try await client.mediaAccess()
            guard !Task.isCancelled, pendingPagePlayback == intent else { return }
            media.update(access)
        }
        play(
            items: resolvedItems,
            startingAt: index,
            title: title,
            from: positionSec,
            shuffled: shuffled,
            listeningSource: listeningSource
        )
    }

    // MARK: - Transport

    func setPlaybackSpeed(_ speed: Double) {
        let bounded = isPodcast ? max(0.5, min(3.0, speed)) : max(0.5, min(2.5, speed))
        if isPodcast {
            preferences.podcastSpeed = bounded
        } else {
            preferences.musicSpeed = bounded
        }
        decks.setPlaybackRate(Float(bounded), isPodcast: isPodcast)
        system.publishProgress()
        presence.publishState()
    }

    func toggle() {
        isPlaying || driver.isTransitioning ? pause() : resume()
    }

    func resume() {
        guard current != nil else { return }
        guard !driver.isTransitioning else { return }
        autoplay.waiting = false
        guard decks.hasPlayableItem, !retryMediaAccess, playbackError == nil else {
            startCurrent(from: positionSec)
            return
        }
        if podcast.finished || decks.hasReachedEnd {
            startCurrent(from: 0)
            return
        }
        system.activateSession()
        listening.resetClock()
        decks.setPlaybackRate(Float(effectivePlaybackSpeed), isPodcast: isPodcast)
        decks.resume()
        isPlaying = true
        system.forgetInterruption()
        system.publishProgress()
        presence.publishState()
    }

    func pause() {
        listening.resetClock()
        podcast.checkpoint()
        driver.cancelTransition()
        decks.pause()
        crossfader.reset()
        if dj.isActive { dj.seams.resetTransition() }
        radio.waiting = false
        autoplay.waiting = false
        isPlaying = false
        system.publishProgress()
        presence.publishState()
    }

    func stop() {
        podcast.checkpoint()
        sleepTimer.cancel()
        podcast.reset()
        pendingPagePlayback = nil
        driver.cancelTransition()
        retryMediaAccess = false
        radio.clear()
        autoplay.reset()
        dj.stopSilentlyIfActive()
        queue = PlayQueue()
        listening.clearPlayback()
        decks.stop()
        crossfader.reset()
        isPlaying = false
        current = nil
        positionSec = 0
        durationSec = nil
        playbackError = nil
        system.clearNowPlaying()
        system.refreshCommandAvailability()
        presence.cancelPendingPublish()
        if socket != nil { presence.publishState() }
    }

    func next() {
        if let id = decks.activeListeningID {
            listening.finish(id: id, duration: decks.durationSec, skipped: true)
        }
        if dj.isActive, let outgoing = current {
            dj.session.recordHeard(outgoing)
        }
        guard queue.skipForward() != nil else { return }
        startCurrent()
    }

    func previous() {
        let former = queue.currentOccurrence?.id
        guard queue.skipBackward(positionSec: positionSec) != nil else { return }
        if queue.currentOccurrence?.id == former {
            seek(to: 0)
        } else {
            startCurrent()
        }
    }

    func seek(to seconds: Double) {
        guard seconds.isFinite else { return }
        var target = seconds
        if isPodcast {
            guard decks.hasPlayableItem, let bounded = podcast.prepareSeek(to: target) else { return }
            target = bounded
        }
        listening.resetClock()
        decks.discardCrossfade()
        crossfader.reset()
        if dj.isActive { dj.seams.resetTransition() }
        decks.seek(to: target)
        positionSec = target
        podcast.checkpoint()
        system.publishProgress()
        presence.publishState()
    }

    // MARK: - Queue Editing

    func setShuffled(_ shuffled: Bool) {
        queue.setShuffled(shuffled)
        loudness.applyCurrentGain()
        queueDidChange()
    }

    func queueDidChange() {
        autoplay.refillWhenNeeded()
        crossfader.discardIfStale()
        if radio.waiting || autoplay.waiting, queue.advanceAfterPlaybackEnded() != nil {
            radio.waiting = false
            autoplay.waiting = false
            startCurrent()
            return
        }
        system.refreshCommandAvailability()
        preloadUpNext()
        loudness.requestLookahead()
        if dj.isActive {
            dj.route.syncFromQueue()
        }
        presence.publishState()
    }

    // MARK: - Decks

    func startCurrent(from requestedStart: Double? = nil, autoPause: Bool = false) {
        driver.startCurrent(from: requestedStart, autoPause: autoPause)
    }

    func preloadUpNext() {
        driver.preloadUpNext()
    }

    func publishNowPlaying(for item: PlayableItem) {
        system.publishNowPlaying(for: item)
    }

    func refreshCommandAvailability() {
        system.refreshCommandAvailability()
    }

    static func playbackFailureCode(_ error: Error) -> String {
        let error = error as NSError
        return "\(error.domain) (\(error.code))"
    }
}
