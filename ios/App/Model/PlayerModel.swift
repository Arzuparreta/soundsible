import AVFoundation
import CryptoKit
import Foundation
import os
import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI
import UIKit

/// Everything that has an opinion about what is sounding, in one place.
///
/// The queue lives in `SoundsibleCore` and is tested on Linux; this type is the
/// wiring between it, the decks, and the surfaces that describe playback to the
/// outside world.
@MainActor
@Observable
final class PlayerModel {
    private(set) var current: CarItem?
    private(set) var isPlaying = false
    private(set) var positionSec: Double = 0
    private(set) var durationSec: Double?
    /// Why the current track stopped, shown under its title until something
    /// else plays.
    private(set) var playbackError: String?
    private(set) var queue = PlayQueue()
    var crossfadeSeconds: Double = UserDefaults.standard.object(
        forKey: "com.soundsible.player.crossfade"
    ) as? Double ?? 0 {
        didSet { UserDefaults.standard.set(crossfadeSeconds, forKey: "com.soundsible.player.crossfade") }
    }

    var repeatMode: RepeatMode {
        get { queue.repeatMode }
        set { queue.repeatMode = newValue; queueDidChange() }
    }

    var isShuffled: Bool { queue.isShuffled }
    var isPodcast: Bool { current?.kind == "podcast_episode" }

    var lyricsRef: Ref? {
        guard let current, !isPodcast, let path = mediaPath(for: current) else { return nil }
        let ref = String(path.dropFirst(MediaAccess.prefix.count))
        guard ref.hasPrefix("item:") || ref.hasPrefix("file:") || ref.hasPrefix("catalog_track:") else { return nil }
        return ref
    }

    private let podcastProgress = PodcastProgressStore()
    private var podcastProgressOwner: String?
    private var podcastPairingKey: String?
    private var lastPodcastCheckpoint: ContinuousClock.Instant = .now
    private var hasPodcastProgress = false
    private var podcastFinished = false
    private var podcastEndSeekPosition: Double?

    private struct ListeningRun {
        let id: UUID
        let occurrenceID: UUID
        let duration: Double
        var playback: ListeningPlayback
    }

    private var listeningAccount: String?
    private var listeningGeneration = UUID()
    private var listeningRuns: [UUID: ListeningRun] = [:]
    private var retryListeningRun: ListeningRun?
    private var listeningSelection: (occurrenceID: UUID, source: String)?

    private let decks = DualDeckPlayer()
    private let session = AudioSessionController()
    private let nowPlaying = NowPlayingPublisher()
    private let commands = RemoteCommandBridge()
    private let offline: OfflineStore
    private let log = Logger(subsystem: "com.soundsible.player", category: "player")

    private var connection: ServerConnection?
    private var client: SoundsibleClient?
    private var mediaAccess: MediaAccess?
    private var mediaTransition: Task<Void, Never>?
    private var retryMediaAccess = false
    private var pendingPagePlayback: UUID?
    private var artwork: ArtworkLoader?
    private var deviceSession: DeviceSession?
    private var instanceID = UUID().uuidString
    private var publicationSeq = 0
    private var publicationTail: Task<Int?, Error>?
    /// Set when an interruption paused us, so we only auto-resume something we
    /// actually stopped.
    private var pausedByInterruption = false
    private var statePublishTask: Task<Void, Never>?
    /// When the engine last heard where playback is.
    private var lastStatePublish: ContinuousClock.Instant?
    private var pendingCrossfade: UUID?
    private var crossfadeOutgoingEnded = false
    private(set) var radioSeed: CarItem?
    private var radioRefillTask: Task<Void, Never>?
    private var waitingForRadio = false
    var isPlanningRadio: Bool { radioRefillTask != nil }
    private(set) var supportsAutoplay = false
    private var autoplayPreference = AutoplayPreference()
    private(set) var canEditAutoplayDefault = false
    private(set) var autoplaySettingsError: String?
    private var autoplaySettingsTask: Task<Void, Never>?
    private var autoplaySaveTask: Task<Void, Never>?
    private var autoplayRefillTask: Task<Void, Never>?
    private var autoplayPlanningRef: Ref?
    private var exhaustedAutoplayRequest: CommandRequest?
    private var waitingForAutoplay = false

    var autoplayEnabled: Bool { autoplayPreference.isEnabled }
    var isPlanningAutoplay: Bool { autoplayRefillTask != nil }
    var autoplayDefault: Bool? { autoplayPreference.accountDefault }
    var isLoadingAutoplayDefault: Bool { autoplaySettingsTask != nil }
    var isSavingAutoplayDefault: Bool { autoplaySaveTask != nil }

    func configureAutoplay(supported: Bool, canEditDefault: Bool = false) {
        supportsAutoplay = supported
        canEditAutoplayDefault = supported && canEditDefault
        if !canEditAutoplayDefault {
            autoplaySaveTask?.cancel()
            autoplaySaveTask = nil
        }
        guard supported else {
            autoplaySettingsTask?.cancel()
            autoplaySettingsTask = nil
            autoplaySettingsError = nil
            autoplayPreference = AutoplayPreference()
            queueDidChange()
            return
        }
        refreshAutoplayDefault()
    }

    func refreshAutoplayDefault() {
        guard supportsAutoplay, autoplaySettingsTask == nil, autoplaySaveTask == nil,
              let client, let station = connection else { return }
        autoplaySettingsError = nil
        autoplaySettingsTask = Task { [weak self] in
            do {
                let enabled = try await client.autoplayDefault(using: station)
                guard let self, !Task.isCancelled, self.connection == station else { return }
                self.autoplaySettingsTask = nil
                let wasEnabled = self.autoplayEnabled
                self.autoplayPreference.loadDefault(enabled, hasPlayback: self.queue.current != nil)
                if self.autoplayEnabled != wasEnabled {
                    self.exhaustedAutoplayRequest = nil
                    self.queueDidChange()
                }
            } catch {
                guard let self, !Task.isCancelled, self.connection == station else { return }
                self.autoplaySettingsTask = nil
                self.autoplaySettingsError = "common.loadFailed"
            }
        }
    }

    func setAutoplayDefault(_ enabled: Bool) {
        guard canEditAutoplayDefault, autoplaySaveTask == nil,
              let previous = autoplayDefault, previous != enabled,
              let client, let station = connection else { return }
        autoplaySettingsTask?.cancel()
        autoplaySettingsTask = nil
        autoplaySettingsError = nil
        autoplaySaveTask = Task { [weak self] in
            do {
                try await client.setAutoplayDefault(enabled, using: station)
                guard let self, !Task.isCancelled, self.connection == station else { return }
                self.autoplaySaveTask = nil
                self.autoplayPreference.saveDefault(enabled, hasPlayback: self.queue.current != nil)
            } catch {
                guard let self, !Task.isCancelled, self.connection == station else { return }
                self.autoplaySaveTask = nil
                self.autoplaySettingsError = "settings.toast.notSaved"
            }
        }
    }

    func setAutoplay(_ enabled: Bool) {
        guard supportsAutoplay, radioSeed == nil else { return }
        autoplayPreference.setOverride(enabled)
        exhaustedAutoplayRequest = nil
        queueDidChange()
    }

    init(offline: OfflineStore) {
        self.offline = offline
        wireDecks()
        wireSession()
        wireCommands()
    }

    /// Point the player at a server. Called once pairing has produced a token.
    func attach(connection: ServerConnection, client: SoundsibleClient) {
        configureListening(account: nil)
        if let previous = self.connection {
            configureAutoplay(supported: false)
            if previous != connection { stop() }
        }
        self.connection = connection
        self.client = client
        let pairing = Data("\(connection.baseURL.absoluteString)\n\(connection.token)".utf8)
        let fingerprint = SHA256.hash(data: pairing).map { String(format: "%02x", $0) }.joined()
        let pairingKey = "com.soundsible.player.podcast-owner." + fingerprint
        podcastPairingKey = pairingKey
        podcastProgressOwner = UserDefaults.standard.string(forKey: pairingKey)
        instanceID = UUID().uuidString
        publicationSeq = 0
        publicationTail = nil
        mediaAccess = nil
        retryMediaAccess = false
        self.artwork = ArtworkLoader(token: connection.token)
        announceDevice()
    }

    /// Remember the account verified for this specific pairing so downloaded
    /// episodes have their progress immediately on an offline launch.
    func setPodcastProgressAccount(_ accountID: String?) {
        guard let connection, let podcastPairingKey else { return }
        let owner = accountID.map { account in
            let stationAccount = Data("\(connection.baseURL.absoluteString)\n\(account)".utf8)
            return SHA256.hash(data: stationAccount).map { String(format: "%02x", $0) }.joined()
        }
        if podcastProgressOwner != owner {
            if podcastProgressOwner != nil { stop() }
            configureAutoplay(supported: false)
        }
        podcastProgressOwner = owner
        UserDefaults.standard.set(owner, forKey: podcastPairingKey)
    }

    /// Tell the engine this device exists and what it is called. Called on
    /// attach and again when the name changes in Settings, which otherwise
    /// only reached the engine on the next launch.
    func announceDevice() {
        if let deviceSession {
            deviceSession.register()
            return
        }
        guard let client else { return }
        let registration = DeviceRegistration(deviceID: DeviceIdentity.id, deviceName: DeviceIdentity.name)
        Task {
            try? await client.registerDevice(registration)
        }
    }

    func detach() {
        configureListening(account: nil)
        setRemoteEnabled(false)
        configureAutoplay(supported: false)
        stop()
        session.deactivate()
        connection = nil
        podcastProgressOwner = nil
        podcastPairingKey = nil
        client = nil
        mediaAccess = nil
        artwork = nil
    }

    func setRemoteEnabled(_ enabled: Bool) {
        if enabled, deviceSession == nil, let connection {
            deviceSession = DeviceSession(connection: connection, instanceID: instanceID, player: self)
        } else if !enabled {
            deviceSession?.disconnect()
            deviceSession = nil
        }
    }

    func publishAfterReconnect() {
        publishStateToServer()
    }

    func configureListening(account: String?) {
        guard listeningAccount != account else { return }
        listeningAccount = account
        listeningGeneration = UUID()
        listeningRuns.removeAll()
        retryListeningRun = nil
    }

    func recordSearchSelection(_ item: CarItem) {
        guard item.kind != "podcast_episode", !item.artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        sendListening(.musicSearchPlayed, item.listeningPayload(source: "search"))
    }

    private func sendListening(_ event: ListeningEvent, _ payload: ListeningEventPayload) {
        guard let account = listeningAccount, let station = connection, let client else { return }
        let generation = listeningGeneration
        let request = ListeningEventRequest(accountId: account, event: event, payload: payload)
        Task { [weak self] in
            guard self?.listeningGeneration == generation else { return }
            // Use the captured credential and account. The station also checks
            // that they still agree before recording. Offline failures drop.
            _ = try? await client.recordListeningEvent(request, using: station)
        }
    }

    private func listeningRun(for occurrence: QueueOccurrence, asset: AVAsset?) -> ListeningRun? {
        guard listeningAccount != nil else { return nil }
        let item = occurrence.item
        let source = occurrence.generatedBy?.rawValue
            ?? (listeningSelection?.occurrenceID == occurrence.id ? listeningSelection?.source : nil)
            ?? item.defaultListeningSource
        let file = (asset as? AVURLAsset).flatMap { asset in
            offline.heldTrackID(for: item).flatMap { offline.localURL(for: $0) == asset.url ? $0 : nil }
        }
        let payload = item.listeningPayload(source: source, localTrackID: file)
        if let retryListeningRun, retryListeningRun.occurrenceID == occurrence.id,
           retryListeningRun.playback.payload == payload {
            return retryListeningRun
        }
        let id = UUID()
        return ListeningRun(
            id: id, occurrenceID: occurrence.id, duration: item.durationSec.map(Double.init) ?? 0,
            playback: ListeningPlayback(payload: payload, id: id)
        )
    }

    private func finishListening(id: UUID, duration: Double?, skipped: Bool) {
        let total = duration ?? listeningRuns[id]?.duration ?? 0
        guard let result = listeningRuns[id]?.playback.finish(duration: total, skipped: skipped) else { return }
        sendListening(result.0, result.1)
    }

    private func resetListeningClock() {
        guard let id = decks.activeListeningID else { return }
        listeningRuns[id]?.playback.discontinuity()
    }

    // MARK: - Starting playback

    /// Play a list from a given position in it, the first track from
    /// `positionSec`.
    private func play(
        items: [CarItem], startingAt index: Int, title: String? = nil, from positionSec: Double? = nil,
        shuffled: Bool = false, listeningSource: String? = nil
    ) {
        pendingPagePlayback = nil
        guard items.indices.contains(index), items[index].isPlayable else { return }
        clearRadio()
        resetAutoplay()
        // Resolve the selected occurrence by position, even when a playlist
        // contains the same musical item more than once.
        let playableIndex = items.prefix(index).filter(\.isPlayable).count
        queue.replaceContext(with: items, startingAt: playableIndex, title: title, shuffled: shuffled)
        listeningSelection = queue.currentOccurrence.flatMap { occurrence in
            listeningSource.map { (occurrence.id, $0) }
        }
        startCurrent(from: positionSec)
    }

    func play(cards: [Card], startingAt index: Int, title: String?, podcastShow: ShowDetails? = nil) async throws {
        guard cards.indices.contains(index), cards[index].playbackItem != nil else { return }
        let items = cards.compactMap { $0.playbackItem(podcastShow: podcastShow) }
        let occurrence = cards[..<index].count { $0.playable != nil }
        try await playCollection(items, startingAt: occurrence, title: title)
    }

    func playCollection(
        _ items: [CarItem], startingAt index: Int, title: String? = nil, from positionSec: Double? = nil,
        shuffled: Bool = false, listeningSource: String? = nil
    ) async throws {
        guard items.indices.contains(index), let client else { return }
        let intent = UUID()
        pendingPagePlayback = intent
        defer { if pendingPagePlayback == intent { pendingPagePlayback = nil } }
        if !offline.isAvailableOffline(items[index]) {
            let access = try await client.mediaAccess()
            guard !Task.isCancelled, pendingPagePlayback == intent else { return }
            mediaAccess = access
        }
        play(items: items, startingAt: index, title: title, from: positionSec, shuffled: shuffled,
             listeningSource: listeningSource)
    }

    func contentArtwork(_ path: MediaPath?) async -> UIImage? {
        guard let path, let connection,
              let url = MediaAccess.stationArtworkURL(for: path, baseURL: connection.baseURL)
        else { return nil }
        return await artwork?.image(at: url)
    }

    func artworkSeed(for path: MediaPath) async -> SRGBColor? {
        guard let connection,
              let url = MediaAccess.stationArtworkURL(for: path, baseURL: connection.baseURL)
        else { return nil }
        return await artwork?.seed(at: url)
    }

    func toggle() {
        isPlaying || mediaTransition != nil ? pause() : resume()
    }

    func resume() {
        guard current != nil else { return }
        guard mediaTransition == nil else { return }
        waitingForAutoplay = false
        // A track that failed to load has no item left to resume; play means
        // "try it again".
        guard decks.hasPlayableItem, !retryMediaAccess, playbackError == nil else {
            startCurrent(from: positionSec)
            return
        }
        // A replay starts a fresh occurrence. Replace the ended AVPlayerItem
        // so an already queued end notification can't finish that new play.
        if podcastFinished || decks.hasReachedEnd {
            startCurrent(from: 0)
            return
        }
        session.activate()
        resetListeningClock()
        decks.resume()
        isPlaying = true
        pausedByInterruption = false
        publishProgress()
        publishStateToServer()
    }

    func pause() {
        resetListeningClock()
        checkpointPodcastProgress()
        mediaTransition?.cancel()
        mediaTransition = nil
        decks.pause()
        pendingCrossfade = nil
        isCrossfading = false
        crossfadeOutgoingEnded = false
        waitingForRadio = false
        waitingForAutoplay = false
        isPlaying = false
        publishProgress()
        publishStateToServer()
    }

    func stop() {
        checkpointPodcastProgress()
        hasPodcastProgress = false
        podcastFinished = false
        podcastEndSeekPosition = nil
        pendingPagePlayback = nil
        mediaTransition?.cancel()
        mediaTransition = nil
        retryMediaAccess = false
        clearRadio()
        resetAutoplay()
        queue = PlayQueue()
        retryListeningRun = nil
        listeningSelection = nil
        decks.stop()
        pendingCrossfade = nil
        isCrossfading = false
        crossfadeOutgoingEnded = false
        isPlaying = false
        current = nil
        positionSec = 0
        durationSec = nil
        playbackError = nil
        nowPlaying.clear()
        refreshCommandAvailability()
        statePublishTask?.cancel()
        if deviceSession != nil { publishStateToServer() }
    }

    func next() {
        if let id = decks.activeListeningID {
            finishListening(id: id, duration: decks.durationSec, skipped: true)
        }
        guard queue.skipForward() != nil else { return }
        startCurrent()
    }

    func previous() {
        let former = queue.currentOccurrence?.id
        guard queue.skipBackward(positionSec: positionSec) != nil else { return }
        // Restarting the same track is a seek, not a track change: rebuilding
        // Now Playing would make the car blink for no reason.
        if queue.currentOccurrence?.id == former {
            seek(to: 0)
        } else {
            startCurrent()
        }
    }

    func skipPodcast(by seconds: Double) {
        guard isPodcast else { return }
        seek(to: positionSec + seconds)
    }

    func seek(to seconds: Double) {
        guard seconds.isFinite else { return }
        var target = seconds
        if isPodcast {
            guard decks.hasPlayableItem,
                  let bounded = PodcastPolicy.progressPosition(max(0, target), duration: durationSec ?? 0)
            else { return }
            target = bounded
            podcastFinished = false
            podcastEndSeekPosition = durationSec.flatMap { $0 > 0 && target >= $0 ? target : nil }
            hasPodcastProgress = true
        }
        resetListeningClock()
        decks.discardCrossfade()
        pendingCrossfade = nil
        isCrossfading = false
        crossfadeOutgoingEnded = false
        decks.seek(to: target)
        positionSec = target
        checkpointPodcastProgress()
        publishProgress()
        publishStateToServer()
    }

    private func checkpointPodcastProgress(completed: Bool = false) {
        guard isPodcast, let item = current, let owner = podcastProgressOwner,
              completed || (hasPodcastProgress && !podcastFinished) else { return }
        let position = completed ? (durationSec ?? positionSec) : positionSec
        podcastProgress.save(item, owner: owner, position: position, duration: durationSec ?? 0, completed: completed)
        lastPodcastCheckpoint = .now
    }

    func flushPodcastProgress() { checkpointPodcastProgress() }

    func setShuffled(_ shuffled: Bool) {
        queue.setShuffled(shuffled)
        queueDidChange()
    }

    func request(_ item: CarItem, playNext: Bool) {
        guard item.isPlayable else { return }
        if queue.isEmpty {
            play(items: [item], startingAt: 0)
            return
        }
        if playNext {
            queue.playNext([item])
        } else {
            queue.addRequests([item])
        }
        queueDidChange()
    }

    func clearRequests() {
        queue.clearRequests()
        queueDidChange()
    }

    func removeContext() {
        queue.removeContext()
        queueDidChange()
    }

    func removeUpcoming(_ id: UUID) {
        guard queue.removeUpcoming(id) else { return }
        queueDidChange()
    }

    func playUpcoming(_ id: UUID) {
        guard queue.playUpcoming(id) else { return }
        pendingPagePlayback = nil
        waitingForRadio = false
        startCurrent()
    }

    func swapUpcoming(_ first: UUID, _ second: UUID) {
        guard queue.swapUpcoming(first, second) else { return }
        queueDidChange()
    }

    func startRadio(from seed: CarItem) async throws {
        guard let ref = seed.radioRef, let client else { return }
        let intent = UUID()
        pendingPagePlayback = intent
        defer { if pendingPagePlayback == intent { pendingPagePlayback = nil } }
        let access = try await client.mediaAccess()
        guard !Task.isCancelled, pendingPagePlayback == intent else { return }
        mediaAccess = access
        if current?.radioRef != ref {
            play(items: [seed], startingAt: 0)
        } else {
            clearRadio()
        }
        resetAutoplay()
        autoplayPreference.setOverride(false)
        queue.replaceGenerated(with: [])
        queue.removeContext()
        radioSeed = seed
        queueDidChange()
        refillRadioWhenNeeded()
    }

    func stopRadio() {
        guard radioSeed != nil else { return }
        pendingPagePlayback = nil
        clearRadio()
        queue.replaceGenerated(with: [])
        queueDidChange()
    }

    private func clearRadio() {
        radioSeed = nil
        radioRefillTask?.cancel()
        radioRefillTask = nil
        waitingForRadio = false
    }

    private func refillRadioWhenNeeded() {
        guard radioRefillTask == nil, let client, let ref = radioSeed?.radioRef,
              queue.upcoming.count(where: { $0.lane == .generated }) < 3
        else { return }
        let excluded = queue.planningExclusions
        radioRefillTask = Task { [weak self] in
            do {
                let result = try await client.sendCommand(
                    .plan, CommandRequest(ref: ref, intent: .radio, exclude: excluded)
                )
                guard let self, !Task.isCancelled, self.radioSeed?.radioRef == ref else { return }
                self.radioRefillTask = nil
                var existing = Set(self.queue.planningExclusions)
                let runway = (result.plan?.items ?? []).compactMap(\.playbackItem).filter {
                    if let ref = $0.radioRef { return existing.insert(ref).inserted }
                    return false
                }
                guard !runway.isEmpty else {
                    self.clearRadio()
                    self.playbackError = "No more songs are available for this Radio."
                    return
                }
                self.queue.appendGenerated(runway)
                self.queueDidChange()
            } catch {
                guard let self, !Task.isCancelled, self.radioSeed?.radioRef == ref else { return }
                self.log.error("Radio planning failed: \(error.localizedDescription, privacy: .public)")
                self.playbackError = "Could not load more songs for Radio."
                self.clearRadio()
            }
        }
    }

    private func resetAutoplay() {
        autoplayPreference.beginPlayback()
        exhaustedAutoplayRequest = nil
        waitingForAutoplay = false
        cancelAutoplayPlan()
    }

    private func cancelAutoplayPlan() {
        autoplayRefillTask?.cancel()
        autoplayRefillTask = nil
        autoplayPlanningRef = nil
    }

    private func refillAutoplayWhenNeeded() {
        guard supportsAutoplay, autoplayEnabled, radioSeed == nil, repeatMode == .off,
              queue.current?.kind != "podcast_episode",
              let client, let station = connection else {
            cancelAutoplayPlan()
            queue.clearAutoplay()
            waitingForAutoplay = false
            return
        }
        let request = queue.autoplayPlanRequest
        if autoplayPlanningRef != request?.ref { cancelAutoplayPlan() }
        guard autoplayRefillTask == nil, let request, exhaustedAutoplayRequest != request else { return }

        autoplayPlanningRef = request.ref
        autoplayRefillTask = Task { [weak self] in
            do {
                var response = try await client.sendCommand(.plan, request, using: station)
                if response.plan?.emptyReason == .temporaryFailure {
                    let delay = min(max(response.plan?.retryAfter ?? 2, 1), 5)
                    try await Task.sleep(for: .seconds(delay))
                    response = try await client.sendCommand(.plan, request, using: station)
                }
                guard let self, !Task.isCancelled else { return }
                self.autoplayRefillTask = nil
                self.autoplayPlanningRef = nil
                var existing = Set(self.queue.planningExclusions)
                let runway = (response.plan?.items ?? []).compactMap(\.playbackItem).filter {
                    guard let ref = $0.radioRef else { return false }
                    return existing.insert(ref).inserted
                }
                if runway.isEmpty {
                    self.exhaustedAutoplayRequest = request
                    self.waitingForAutoplay = false
                    return
                }
                self.exhaustedAutoplayRequest = nil
                self.queue.appendGenerated(Array(runway.prefix(request.limit ?? autoplayRunwayTarget)), from: .autoplay)
                self.queueDidChange()
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.autoplayRefillTask = nil
                self.autoplayPlanningRef = nil
                self.exhaustedAutoplayRequest = request
                self.waitingForAutoplay = false
                self.log.debug("Autoplay planning failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func queueDidChange() {
        refillAutoplayWhenNeeded()
        if let pendingCrossfade, repeatMode == .one || pendingCrossfade != queue.nextOccurrence?.id {
            decks.discardCrossfade()
            self.pendingCrossfade = nil
            isCrossfading = false
            if crossfadeOutgoingEnded {
                crossfadeOutgoingEnded = false
                if queue.advanceAfterPlaybackEnded() != nil {
                    startCurrent()
                } else {
                    pause()
                }
            }
        }
        if (waitingForRadio || waitingForAutoplay), queue.advanceAfterPlaybackEnded() != nil {
            waitingForRadio = false
            waitingForAutoplay = false
            startCurrent()
            return
        }
        refreshCommandAvailability()
        preloadUpNext()
    }

    // MARK: - The actual track change

    private func startCurrent(from requestedStart: Double? = nil) {
        checkpointPodcastProgress()
        hasPodcastProgress = false
        podcastFinished = false
        podcastEndSeekPosition = nil
        lastPodcastCheckpoint = .now
        mediaTransition?.cancel()
        mediaTransition = nil
        guard let occurrence = queue.currentOccurrence else { stop(); return }
        let item = occurrence.item
        if retryListeningRun?.occurrenceID != occurrence.id { retryListeningRun = nil }
        let renew = retryMediaAccess && current?.id == item.id && !offline.isAvailableOffline(item)
        retryMediaAccess = false
        let startSec = requestedStart ?? podcastProgressOwner.map {
            podcastProgress.position(for: item, owner: $0)
        } ?? 0
        current = item
        waitingForAutoplay = false
        refillAutoplayWhenNeeded()
        durationSec = item.durationSec.map(Double.init)
        positionSec = startSec
        playbackError = nil
        guard !renew, let asset = asset(for: item) else {
            decks.stop()
            isPlaying = false
            pendingCrossfade = nil
            isCrossfading = false
            crossfadeOutgoingEnded = false
            publishNowPlaying(for: item)
            refreshCommandAvailability()
            guard let client, let station = connection, mediaPath(for: item) != nil else {
                playbackError = "This track is unavailable."
                publishStateToServer()
                return
            }
            mediaTransition = Task { [weak self] in
                if renew { await client.forgetMediaAccess(using: station) }
                let access = try? await client.mediaAccess()
                guard let self, !Task.isCancelled, self.connection == station,
                      self.queue.currentOccurrence?.id == occurrence.id else { return }
                self.mediaTransition = nil
                guard let access else {
                    self.playbackError = "Could not reach the station to play this track."
                    self.retryMediaAccess = renew
                    self.publishStateToServer()
                    return
                }
                self.mediaAccess = access
                guard let asset = self.asset(for: item) else {
                    self.playbackError = "This track is unavailable."
                    self.publishStateToServer()
                    return
                }
                self.playCurrent(occurrence, asset: asset, from: self.positionSec)
            }
            return
        }
        playCurrent(occurrence, asset: asset, from: startSec)
    }

    private func playCurrent(_ occurrence: QueueOccurrence, asset: AVAsset, from startSec: Double) {
        let item = occurrence.item
        // Set before Now Playing is published: the lock screen reads the rate
        // from it, and a rate of 0 drew a paused player for a track that was
        // starting.
        isPlaying = true
        session.activate()

        let run = listeningRun(for: occurrence, asset: asset)
        retryListeningRun = nil
        pendingCrossfade = nil
        isCrossfading = false
        crossfadeOutgoingEnded = false
        decks.play(asset: asset, startAt: startSec, listeningID: run?.id)
        if let run { listeningRuns[run.id] = run }
        publishNowPlaying(for: item)

        if let trackID = offline.heldTrackID(for: item) { offline.markPlayed(trackID) }
        refreshCommandAvailability()
        preloadUpNext()
        publishStateToServer()
        refillRadioWhenNeeded()
    }

    /// Where the bytes for an item come from.
    ///
    /// A downloaded file wins over the network every time — it is the whole
    /// point of the offline feature, and in a car it is the difference between
    /// music and a spinner in a tunnel.
    private func asset(for item: CarItem) -> AVAsset? {
        if let trackID = offline.heldTrackID(for: item), let local = offline.localURL(for: trackID) {
            log.info("\(item.id, privacy: .public) plays from its download")
            return AVURLAsset(url: local)
        }
        // Old cached rows are still playable from a copy, or through their
        // collection reference once the station can be reached.
        guard let path = mediaPath(for: item), let url = mediaAccess?.url(for: path) else { return nil }
        return AVURLAsset(url: url)
    }

    private func mediaPath(for item: CarItem) -> MediaPath? {
        item.streamURL.flatMap { $0.hasPrefix(MediaAccess.prefix) ? $0 : nil }
            ?? item.radioRef.map { MediaAccess.prefix + $0 }
    }

    private func preloadUpNext() {
        let next = repeatMode == .one ? nil : queue.upNext
        decks.preload(asset: next.flatMap(asset(for:)))
    }

    // MARK: - Publishing

    private func publishNowPlaying(for item: CarItem) {
        guard let artwork else { return }
        let artworkURL = item.artworkURL.flatMap { connection?.resolve($0) }
        nowPlaying.publish(
            item: item,
            durationSec: durationSec,
            positionSec: positionSec,
            rate: isPlaying ? 1 : 0,
            artworkURL: artworkURL,
            artworkLoader: artwork
        )
    }

    private func publishProgress() {
        nowPlaying.updatePlaybackProgress(
            positionSec: positionSec,
            rate: isPlaying ? 1 : 0
        )
    }

    private func refreshCommandAvailability() {
        commands.updateAvailability(
            hasNext: queue.upNext != nil,
            hasPrevious: queue.count > 1,
            isPodcast: isPodcast
        )
    }

    /// Tell the engine what this device is doing, without letting it become a
    /// request per second.
    private func publishStateToServer() {
        guard client != nil, current != nil || deviceSession != nil else { return }
        lastStatePublish = .now
        statePublishTask?.cancel()
        statePublishTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(200))
                _ = try await self?.publishNow()
            } catch is CancellationError {
                return
            } catch {
                self?.log.debug("Playback state update failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func publishNow() async throws -> Int? {
        guard let client, let connection else { return nil }
        publicationSeq += 1
        let trackID = current.map { $0.trackID ?? $0.itemID ?? $0.id }
        let track: [String: JSONValue]? = current.map { item in
            var value: [String: JSONValue] = [
                "id": .string(item.trackID ?? item.itemID ?? item.id),
                "title": .string(item.title), "artist": .string(item.artist), "album": .string(item.album),
            ]
            if let itemID = item.itemID { value["item_id"] = .string(itemID) }
            return value
        }
        var live: [String: JSONValue] = [
            "phase": .string(current == nil ? "idle" : isPlaying ? "playing" : "paused"),
        ]
        if let durationSec, durationSec.isFinite { live["duration"] = .number(durationSec) }
        let state = RemotePlaybackState(
            trackID: trackID, positionSec: positionSec, isPlaying: isPlaying, deviceID: DeviceIdentity.id,
            instanceID: instanceID, sequence: publicationSeq, track: track, live: live
        )
        let previous = publicationTail
        let instanceID = self.instanceID
        let publication = Task { [weak self] () throws -> Int? in
            _ = await previous?.result
            guard let self, self.connection == connection, self.instanceID == instanceID else { return nil }
            return try await client.publishPlaybackState(state, using: connection).rev
        }
        publicationTail = publication
        return try await publication.value
    }

    enum RemoteResult {
        case applied(Int)
        case rejected(String)
    }

    func executeRemote(_ event: DeviceCommand, instanceID: String) async -> RemoteResult {
        guard self.instanceID == instanceID, deviceSession != nil else { return .rejected("invalid_state") }
        guard RemoteTransportCommand.names.contains(event.name) else { return .rejected("unsupported") }
        guard let command = RemoteTransportCommand(event) else { return .rejected("invalid") }
        guard current != nil else { return .rejected("nothing_playing") }
        switch command {
        case .play:
            if !isPlaying { resume() }
        case .pause:
            if isPlaying || mediaTransition != nil { pause() }
        case .next:
            guard queue.upNext != nil else { return .rejected("invalid_state") }
            next()
        case .previous: previous()
        case let .seek(position):
            guard let durationSec, durationSec.isFinite else { return .rejected("invalid_state") }
            seek(to: min(position, durationSec))
        case let .shuffle(enabled): setShuffled(enabled)
        case let .repeatMode(mode): repeatMode = mode
        case .stopRadio: stopRadio()
        }
        statePublishTask?.cancel()
        do {
            if let revision = try await publishNow(), self.instanceID == instanceID {
                return .applied(revision)
            }
        } catch {
            log.error("Remote command state update failed: \(error.localizedDescription, privacy: .public)")
        }
        return .rejected("invalid_state")
    }

    // MARK: - Wiring

    private func wireDecks() {
        decks.onListeningSample = { [weak self] id, position, duration, audible in
            guard let self else { return }
            let total = duration ?? self.listeningRuns[id]?.duration ?? 0
            guard let result = self.listeningRuns[id]?.playback.sample(
                position: position, duration: total, audible: audible
            ) else { return }
            self.sendListening(result.0, result.1)
        }
        decks.onListeningEnded = { [weak self] id, duration in
            self?.finishListening(id: id, duration: duration, skipped: false)
        }
        decks.onListeningFailed = { [weak self] id in
            guard let self, var run = self.listeningRuns.removeValue(forKey: id) else { return }
            run.playback.failed()
            if self.decks.activeListeningID == id { self.retryListeningRun = run }
        }
        decks.onListeningRetired = { [weak self] id in
            self?.listeningRuns.removeValue(forKey: id)
        }
        decks.onProgress = { [weak self] position in
            guard let self else { return }
            self.positionSec = position
            if self.durationSec == nil || self.isPodcast,
               let duration = self.decks.durationSec { self.durationSec = duration }
            if let target = self.podcastEndSeekPosition, position > target + 0.05 {
                self.podcastEndSeekPosition = nil
            }
            if self.isPodcast, self.isPlaying, position > 0, self.podcastEndSeekPosition == nil {
                self.hasPodcastProgress = true
                if self.lastPodcastCheckpoint.duration(to: .now) >= .seconds(PodcastPolicy.checkpointSeconds) {
                    self.checkpointPodcastProgress()
                }
            }

            // Position while playing reaches the engine every 15 s
            // (docs/internal/remote/CONTRACT.md). Publishing only on transport
            // changes left Recently Played resuming from where the track
            // started, not from where the listener got to.
            if self.isPlaying,
               let last = self.lastStatePublish,
               last.duration(to: .now) >= .seconds(15) {
                self.publishStateToServer()
            }

            // Start the fade early enough that it ends as the track does.
            if self.crossfadeSeconds > 0,
               let duration = self.durationSec,
               duration - position <= self.crossfadeSeconds,
               self.queue.upNext != nil,
               self.isPlaying {
                self.beginCrossfadeToNext()
            }
        }
        decks.onPlaybackEnded = { [weak self] in
            guard let self else { return }
            if self.isCrossfading, self.pendingCrossfade != nil {
                // The incoming deck is already being prepared. Advancing here
                // would rename the queue before that deck has produced audio.
                self.crossfadeOutgoingEnded = true
                return
            }
            if self.isPodcast {
                self.podcastFinished = self.podcastEndSeekPosition == nil
                if self.podcastFinished { self.checkpointPodcastProgress(completed: true) }
            }
            guard self.queue.advanceAfterPlaybackEnded() != nil else {
                self.pause()
                self.refillRadioWhenNeeded()
                self.refillAutoplayWhenNeeded()
                self.waitingForRadio = self.radioRefillTask != nil
                self.waitingForAutoplay = self.autoplayRefillTask != nil
                return
            }
            self.startCurrent()
        }
        decks.onCrossfadeHandover = { [weak self] in
            guard let self, let pending = self.pendingCrossfade else { return }
            guard self.queue.nextOccurrence?.id == pending,
                  let item = self.queue.skipForward() else {
                self.pendingCrossfade = nil
                self.isCrossfading = false
                return
            }
            self.pendingCrossfade = nil
            self.crossfadeOutgoingEnded = false
            self.isCrossfading = false
            self.current = item
            self.durationSec = self.decks.durationSec ?? item.durationSec.map(Double.init)
            self.publishNowPlaying(for: item)
            self.refreshCommandAvailability()
            if let trackID = self.offline.heldTrackID(for: item) { self.offline.markPlayed(trackID) }
            self.preloadUpNext()
            self.refillRadioWhenNeeded()
            self.refillAutoplayWhenNeeded()
        }
        decks.onCrossfadeFailed = { [weak self] error in
            guard let self else { return }
            let detail = error.map { Self.playbackFailureCode($0) } ?? "incoming deck did not become playable"
            self.log.error("Crossfade preparation failed: \(detail, privacy: .public)")
            self.pendingCrossfade = nil
            self.isCrossfading = false
            if self.crossfadeOutgoingEnded {
                self.crossfadeOutgoingEnded = false
                guard self.queue.skipForward() != nil else {
                    self.pause()
                    return
                }
                // The outgoing item is over; retry the same successor as an
                // ordinary load without ever publishing it before play starts.
                self.startCurrent()
            }
        }
        decks.onPlaybackFailed = { [weak self] error in
            guard let self else { return }
            let detail = error.map { Self.playbackFailureCode($0) } ?? "no reason given"
            self.log.error("Playback of \(self.current?.id ?? "?", privacy: .public) failed: \(detail, privacy: .public)")
            self.playbackError = "This track could not be played."
            self.retryMediaAccess = self.current.map { !self.offline.isAvailableOffline($0) } ?? false
            self.pause()
        }
    }

    private var isCrossfading = false

    private static func playbackFailureCode(_ error: Error) -> String {
        let error = error as NSError
        return "\(error.domain) (\(error.code))"
    }

    private func beginCrossfadeToNext() {
        guard repeatMode != .one, !isCrossfading, !decks.isFading, !isPodcast,
              let next = queue.nextOccurrence, next.item.kind != "podcast_episode",
              let asset = asset(for: next.item) else {
            return
        }
        isCrossfading = true
        pendingCrossfade = next.id
        crossfadeOutgoingEnded = false
        let run = listeningRun(for: next, asset: asset)
        if let run { listeningRuns[run.id] = run }
        decks.crossfade(to: asset, duration: crossfadeSeconds, listeningID: run?.id)
    }

    private func wireSession() {
        session.onInterruptionBegan = { [weak self] in
            guard let self, self.isPlaying else { return }
            self.pausedByInterruption = true
            self.pause()
        }
        session.onInterruptionEnded = { [weak self] shouldResume in
            guard let self, self.pausedByInterruption else { return }
            self.pausedByInterruption = false
            if shouldResume { self.resume() }
        }
        session.onRouteGone = { [weak self] in
            // Bluetooth dropped or headphones came out. Playing on aloud through
            // the phone speaker is never what somebody wanted.
            self?.pause()
        }
    }

    private func wireCommands() {
        commands.connect(
            RemoteCommandBridge.Handlers(
                play: { [weak self] in self?.resume() },
                pause: { [weak self] in self?.pause() },
                toggle: { [weak self] in self?.toggle() },
                next: { [weak self] in self?.next() },
                previous: { [weak self] in self?.previous() },
                seek: { [weak self] position in self?.seek(to: position) },
                skipForward: { [weak self] interval in
                    self?.skipPodcast(by: interval)
                },
                skipBackward: { [weak self] interval in
                    self?.skipPodcast(by: -interval)
                }
            )
        )
    }
}
