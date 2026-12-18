import AVFoundation
import Foundation
import os
import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import SwiftUI
import UIKit

/// Coordinates playback across DualDeckPlayer, PlayQueue, Remote Control,
/// Podcast progress, ReplayGain 2.0 loudness, DJ mode, and listening events.
@MainActor
@Observable
final class PlayerModel {
    struct ListeningRun {
        let id: UUID
        let occurrenceID: UUID
        let duration: Double
        var playback: ListeningPlayback
    }

    var current: PlayableItem?
    var isPlaying = false
    var positionSec: Double = 0
    var durationSec: Double?
    /// Why the current track stopped, shown under its title until something else plays.
    var playbackError: String?
    var queue = PlayQueue()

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
    var canUseRemote: Bool { isRemoteEnabled }
    var djActive: Bool { djSession.isActive }

    func isCurrent(_ item: PlayableItem) -> Bool {
        guard let current else { return false }
        if current.id == item.id { return true }
        if let currentTrackID = current.trackID, let candidate = item.trackID, currentTrackID == candidate {
            return true
        }
        return false
    }

    var hasActiveMiniPlayer: Bool {
        if remoteControl.target != .local {
            return remoteControl.watchedState?.track != nil
                || remoteControl.targetDevice?.playing != nil
        }
        return current != nil
    }

    var remoteDisplayTitle: String {
        remoteControl.watchedState?.track?.title
            ?? remoteControl.targetDevice?.playing?.track.title
            ?? remoteControl.targetDevice?.deviceName
            ?? StationMessages.shell("deviceSheet.fallbackDevice")
    }

    var remoteDisplaySubtitle: String {
        let artist = remoteControl.watchedState?.track?.artist
            ?? remoteControl.targetDevice?.playing?.track.artist
            ?? ""
        let device = remoteControl.targetDevice?.deviceName ?? ""
        if !device.isEmpty {
            return StationMessages.native("connect.controllingRemote", params: ["device": device])
                + (artist.isEmpty ? "" : " · \(artist)")
        }
        return artist
    }

    var remoteIsPlaying: Bool {
        remoteControl.watchedState?.isPlaying
            ?? remoteControl.targetDevice?.playing?.isPlaying
            ?? false
    }

    func editableStationFile(for item: PlayableItem?, in collection: SyncCollection?) -> CollectionSong? {
        guard let item, let collection,
              let ref = item.stationFileRef ?? collection.itemRef(for: item) else { return nil }
        return collection.editableMusicFile(ref: ref, trackID: item.trackID)
    }

    func resolvedCurrentDisplay(in collection: SyncCollection?) -> (
        title: String,
        artist: String,
        artwork: MediaPath?,
        stationFile: CollectionSong?
    ) {
        let stationFile = editableStationFile(for: current, in: collection)
        let title = stationFile?.title ?? current?.title ?? ""
        let artist = stationFile?.artist ?? current?.artist ?? ""
        let artwork: MediaPath? = {
            if let stationFile, stationFile.artworkRevision != nil {
                return collection?.fileArtwork(stationFile)
            }
            return current?.artworkURL
        }()
        return (title, artist, artwork, stationFile)
    }

    var lyricsRef: Ref? {
        guard let current, !isPodcast, let path = mediaPath(for: current) else { return nil }
        let ref = String(path.dropFirst(MediaAccess.prefix.count))
        guard ref.hasPrefix("item:") || ref.hasPrefix("file:") || ref.hasPrefix("catalog_track:") else { return nil }
        return ref
    }

    let decks = DualDeckPlayer()
    let session = AudioSessionController()
    let nowPlaying = NowPlayingPublisher()
    let commands = RemoteCommandBridge()
    let offline: OfflineStore
    let preferences: PreferencesStore

    // MARK: - Subsystems & Internal State

    @ObservationIgnored let podcastProgress = PodcastProgressStore()
    @ObservationIgnored var podcastProgressOwner: String?
    @ObservationIgnored var podcastPairingKey: String?
    @ObservationIgnored var lastPodcastCheckpoint: ContinuousClock.Instant = .now
    @ObservationIgnored var hasPodcastProgress = false
    @ObservationIgnored var podcastFinished = false
    @ObservationIgnored var podcastEndSeekPosition: Double?

    @ObservationIgnored var listeningAccount: String?
    @ObservationIgnored var listeningGeneration = UUID()
    @ObservationIgnored var listeningRuns: [UUID: ListeningRun] = [:]
    @ObservationIgnored var retryListeningRun: ListeningRun?
    @ObservationIgnored var listeningSelection: (occurrenceID: UUID, source: String)?

    var connection: ServerConnection?
    var client: SoundsibleClient?
    @ObservationIgnored var collectionProvider: (() -> SyncCollection?)?
    var mediaAccess: MediaAccess?
    @ObservationIgnored var mediaTransition: Task<Void, Never>?
    var retryMediaAccess = false
    @ObservationIgnored var pendingPagePlayback: UUID?
    var artworkService: ArtworkService?
    var socket: StationSocket?
    var isRemoteEnabled = false

    private(set) var instanceID = UUID().uuidString
    @ObservationIgnored var publicationSeq = 0
    @ObservationIgnored var publicationTail: Task<Int?, Error>?
    @ObservationIgnored var pausedByInterruption = false
    @ObservationIgnored var statePublishTask: Task<Void, Never>?
    @ObservationIgnored var lastStatePublish: ContinuousClock.Instant?
    @ObservationIgnored var pendingCrossfade: UUID?
    @ObservationIgnored var crossfadeOutgoingEnded = false
    @ObservationIgnored var isCrossfading = false

    var radioSeed: PlayableItem?
    @ObservationIgnored var radioRefillTask: Task<Void, Never>?
    @ObservationIgnored var waitingForRadio = false
    var isPlanningRadio: Bool { radioRefillTask != nil }

    var supportsAutoplay = false
    var autoplayPreference = AutoplayPreference()
    var canEditAutoplayDefault = false
    var autoplaySettingsError: String?
    @ObservationIgnored var autoplaySettingsTask: Task<Void, Never>?
    @ObservationIgnored var autoplaySaveTask: Task<Void, Never>?
    @ObservationIgnored var autoplayRefillTask: Task<Void, Never>?
    @ObservationIgnored var autoplayPlanningRef: Ref?
    @ObservationIgnored var exhaustedAutoplayRequest: CommandRequest?
    @ObservationIgnored var waitingForAutoplay = false

    var autoplayEnabled: Bool { autoplayPreference.isEnabled }
    var isPlanningAutoplay: Bool { autoplayRefillTask != nil }
    var autoplayDefault: Bool? { autoplayPreference.accountDefault }
    var isLoadingAutoplayDefault: Bool { autoplaySettingsTask != nil }
    var isSavingAutoplayDefault: Bool { autoplaySaveTask != nil }

    var volumeLevelingEnabled = false
    var djMixingEnabled = true
    var djSession = DjSessionState()
    var djError: String?
    @ObservationIgnored var djTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var djRefinedTransitionPair: String?

    @ObservationIgnored var sleepTimerTask: Task<Void, Never>?
    var sleepTimerRemainingSec: Int?
    var sleepTimerEndOfTrack = false

    var remoteControl = RemoteControlStore()
    var remoteDisplayTick = 0
    @ObservationIgnored var remoteTickTask: Task<Void, Never>?

    @ObservationIgnored var loudnessRequestTask: Task<Void, Never>?
    @ObservationIgnored var requestedLoudnessIDs: Set<String> = []

    init(offline: OfflineStore, preferences: PreferencesStore = PreferencesStore()) {
        self.offline = offline
        self.preferences = preferences
        commands.updateSkipIntervals(
            back: preferences.podcastSkipBackSec,
            forward: preferences.podcastSkipForwardSec
        )
        wireDecks()
        wireSession()
        wireCommands()
    }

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
        configureListening(account: nil)
        if let previous = self.connection {
            configureAutoplay(supported: false)
            if previous != connection { stop() }
        }
        self.connection = connection
        self.client = client
        self.artworkService = artworkService
        self.socket = socket
        let fingerprint = CredentialHash.owner(for: connection)
        let pairingKey = "com.soundsible.player.podcast-owner." + fingerprint
        podcastPairingKey = pairingKey
        podcastProgressOwner = UserDefaults.standard.string(forKey: pairingKey)
        instanceID = UUID().uuidString
        publicationSeq = 0
        publicationTail = nil
        mediaAccess = nil
        retryMediaAccess = false
        announceDevice()
    }

    /// Updates credentials seamlessly after in-place token rotation (`changePassword`),
    /// preserving active playback, queue, and podcast progress ownership.
    func rotateConnection(
        _ updated: ServerConnection,
        artworkService: ArtworkService,
        socket: StationSocket
    ) {
        let oldKey = podcastPairingKey
        let newFingerprint = CredentialHash.owner(for: updated)
        let newKey = "com.soundsible.player.podcast-owner." + newFingerprint
        if let oldKey, oldKey != newKey, let owner = podcastProgressOwner {
            UserDefaults.standard.set(owner, forKey: newKey)
        }
        self.connection = updated
        self.artworkService = artworkService
        self.socket = socket
        self.podcastPairingKey = newKey
        self.mediaAccess = nil
        offline.updateMediaAccess(nil)
        announceDevice()
    }

    func announceDevice() {
        if let socket, isRemoteEnabled {
            socket.register(includeRemoteCommands: true)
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
        cancelDjTasks()
        djSession = DjSessionState()
        djRefinedTransitionPair = nil
        stopRemoteDisplayTicker()
        remoteControl = RemoteControlStore()
        stop()
        session.deactivate()
        connection = nil
        podcastProgressOwner = nil
        podcastPairingKey = nil
        client = nil
        mediaAccess = nil
        offline.updateMediaAccess(nil)
        artworkService = nil
        socket = nil
    }

    func setRemoteEnabled(_ enabled: Bool) {
        isRemoteEnabled = enabled
        socket?.register(includeRemoteCommands: enabled)
        if !enabled {
            remoteControl = RemoteControlStore()
            stopRemoteDisplayTicker()
        }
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
               let duration = self.decks.durationSec {
                self.durationSec = duration
            }
            if let target = self.podcastEndSeekPosition, position > target + 0.05 {
                self.podcastEndSeekPosition = nil
            }
            if self.isPodcast, self.isPlaying, position > 0, self.podcastEndSeekPosition == nil {
                self.hasPodcastProgress = true
                if self.lastPodcastCheckpoint.duration(to: .now) >= .seconds(PodcastPolicy.checkpointSeconds) {
                    self.checkpointPodcastProgress()
                }
            }

            if self.isPlaying,
               let last = self.lastStatePublish,
               last.duration(to: .now) >= .seconds(15) {
                self.publishStateToServer()
            }

            if self.djSession.isActive {
                self.triggerDjMixIfNeeded(at: position)
            } else if self.crossfadeSeconds > 0,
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
                self.crossfadeOutgoingEnded = true
                return
            }
            if self.isPodcast {
                self.podcastFinished = self.podcastEndSeekPosition == nil
                if self.podcastFinished { self.checkpointPodcastProgress(completed: true) }
            }
            if self.sleepTimerEndOfTrack {
                self.sleepTimerEndOfTrack = false
                self.sleepTimerTask?.cancel()
                self.sleepTimerTask = nil
                self.sleepTimerRemainingSec = nil
                self.pause()
                return
            }
            if self.djSession.isActive, let ended = self.current {
                self.djSession.recordHeard(ended)
            }
            guard self.queue.advanceAfterPlaybackEnded() != nil else {
                self.pause()
                self.refillRadioWhenNeeded()
                self.refillAutoplayWhenNeeded()
                self.waitingForRadio = self.radioRefillTask != nil
                self.waitingForAutoplay = self.autoplayRefillTask != nil
                if self.djSession.isActive {
                    Task { await self.repairDjRoute() }
                }
                return
            }
            self.startCurrent()
        }

        decks.onCrossfadeHandover = { [weak self] in
            guard let self, let pending = self.pendingCrossfade else { return }
            if self.djSession.isActive, let previous = self.current {
                self.djSession.recordHeard(previous)
            }
            guard self.queue.nextOccurrence?.id == pending,
                  let item = self.queue.skipForward() else {
                self.pendingCrossfade = nil
                self.isCrossfading = false
                self.djSession.transitionPhase = .idle
                self.djSession.transitionTargetQueueID = nil
                self.djSession.transitionAtSec = nil
                return
            }
            self.pendingCrossfade = nil
            self.crossfadeOutgoingEnded = false
            self.isCrossfading = false
            self.current = item
            if self.djSession.isActive {
                self.djSession.currentQueueID = self.queue.currentOccurrence?.queueID
                self.djSession.transitionPhase = .idle
                self.djSession.transitionTargetQueueID = nil
                self.djSession.transitionAtSec = nil
            }
            self.durationSec = self.decks.durationSec ?? item.durationSec.map(Double.init)
            self.applyCurrentLoudnessGain()
            self.publishNowPlaying(for: item)
            self.refreshCommandAvailability()
            if let trackID = self.offline.heldTrackID(for: item) { self.offline.markPlayed(trackID) }
            self.publishStateToServer()
            self.refillRadioWhenNeeded()
            self.refillAutoplayWhenNeeded()
            self.requestLookaheadLoudness()
        }

        decks.onCrossfadeFinished = { [weak self] in
            guard let self else { return }
            self.preloadUpNext()
            if self.djSession.isActive {
                self.syncDjWorkRunway()
                self.refineUpcomingTransitionIfNeeded()
            }
        }

        decks.onCrossfadeFailed = { [weak self] error in
            guard let self else { return }
            let detail = error.map { Self.playbackFailureCode($0) } ?? "incoming deck did not become playable"
            Log.playback.error("Crossfade preparation failed: \(detail, privacy: .public)")
            self.pendingCrossfade = nil
            self.isCrossfading = false
            if self.djSession.isActive {
                self.djSession.transitionPhase = .idle
                self.djSession.transitionTargetQueueID = nil
                self.djSession.transitionAtSec = nil
            }
            if self.crossfadeOutgoingEnded {
                self.crossfadeOutgoingEnded = false
                guard self.queue.skipForward() != nil else {
                    self.pause()
                    return
                }
                self.startCurrent()
            }
        }

        decks.onPlaybackFailed = { [weak self] error in
            guard let self else { return }
            let detail = error.map { Self.playbackFailureCode($0) } ?? "no reason given"
            Log.playback.error("Playback of \(self.current?.id ?? "?", privacy: .public) failed: \(detail, privacy: .public)")
            self.playbackError = "This track could not be played."
            self.retryMediaAccess = self.current.map { !self.offline.isAvailableOffline($0) } ?? false
            self.pause()
        }
    }

    static func playbackFailureCode(_ error: Error) -> String {
        let error = error as NSError
        return "\(error.domain) (\(error.code))"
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
