import AVFoundation
import Foundation
import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import UIKit

extension PlayerModel {
    // MARK: - Autoplay & Radio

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

    func startRadio(from seed: PlayableItem) async throws {
        guard let ref = seed.radioRef, let client else { return }
        stopDjSilentlyIfActive()
        let intent = UUID()
        pendingPagePlayback = intent
        defer { if pendingPagePlayback == intent { pendingPagePlayback = nil } }
        let access = try await client.mediaAccess()
        guard !Task.isCancelled, pendingPagePlayback == intent else { return }
        mediaAccess = access
        offline.updateMediaAccess(access)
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

    func clearRadio() {
        radioSeed = nil
        radioRefillTask?.cancel()
        radioRefillTask = nil
        waitingForRadio = false
    }

    func refillRadioWhenNeeded() {
        guard !djSession.isActive,
              radioRefillTask == nil,
              let client,
              let ref = radioSeed?.radioRef,
              queue.upcoming.count(where: { $0.lane == .generated }) < 3 else {
            return
        }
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
                Log.playback.error("Radio planning failed: \(error.localizedDescription, privacy: .public)")
                self.playbackError = "Could not load more songs for Radio."
                self.clearRadio()
            }
        }
    }

    func resetAutoplay() {
        autoplayPreference.beginPlayback()
        exhaustedAutoplayRequest = nil
        waitingForAutoplay = false
        cancelAutoplayPlan()
    }

    func cancelAutoplayPlan() {
        autoplayRefillTask?.cancel()
        autoplayRefillTask = nil
        autoplayPlanningRef = nil
    }

    func refillAutoplayWhenNeeded() {
        guard !djSession.isActive,
              supportsAutoplay, autoplayEnabled, radioSeed == nil, repeatMode == .off,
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
                self.queue.appendGenerated(
                    Array(runway.prefix(request.limit ?? autoplayRunwayTarget)),
                    from: .autoplay
                )
                self.queueDidChange()
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.autoplayRefillTask = nil
                self.autoplayPlanningRef = nil
                self.exhaustedAutoplayRequest = request
                self.waitingForAutoplay = false
                Log.playback.debug("Autoplay planning failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    // MARK: - Speed & Sleep Timer

    var effectivePlaybackSpeed: Double {
        isPodcast ? preferences.podcastSpeed : preferences.musicSpeed
    }

    func setPlaybackSpeed(_ speed: Double) {
        let bounded = isPodcast ? max(0.5, min(3.0, speed)) : max(0.5, min(2.5, speed))
        if isPodcast {
            preferences.podcastSpeed = bounded
        } else {
            preferences.musicSpeed = bounded
        }
        decks.setPlaybackRate(Float(bounded), isPodcast: isPodcast)
        publishProgress()
        publishStateToServer()
    }

    func startSleepTimer(minutes: Int) {
        cancelSleepTimer()
        let seconds = max(60, minutes * 60)
        sleepTimerRemainingSec = seconds
        sleepTimerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                if let remaining = self.sleepTimerRemainingSec {
                    if remaining <= 1 {
                        self.sleepTimerRemainingSec = nil
                        self.sleepTimerTask = nil
                        self.pause()
                        return
                    }
                    self.sleepTimerRemainingSec = remaining - 1
                } else {
                    return
                }
            }
        }
    }

    func setSleepTimerEndOfTrack() {
        cancelSleepTimer()
        sleepTimerEndOfTrack = true
    }

    func cancelSleepTimer() {
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        sleepTimerRemainingSec = nil
        sleepTimerEndOfTrack = false
    }

    // MARK: - Starting Playback & Queue Operations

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
        stopDjSilentlyIfActive()
        clearRadio()
        resetAutoplay()
        let playableIndex = items.prefix(index).filter(\.isPlayable).count
        queue.replaceContext(with: items, startingAt: playableIndex, title: title, shuffled: shuffled)
        listeningSelection = queue.currentOccurrence.flatMap { occurrence in
            listeningSource.map { (occurrence.id, $0) }
        }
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
        let resolvedItems = await resolvePlayableItems(items)
        guard !Task.isCancelled, pendingPagePlayback == intent else { return }
        if !offline.isAvailableOffline(resolvedItems[index]) {
            let access = try await client.mediaAccess()
            guard !Task.isCancelled, pendingPagePlayback == intent else { return }
            mediaAccess = access
            offline.updateMediaAccess(access)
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

    func resolvePlayableItem(_ item: PlayableItem) async -> PlayableItem {
        guard mediaPath(for: item) == nil,
              !offline.isAvailableOffline(item),
              let client else {
            return item
        }
        if let vid = item.listeningEvidence?.youtubeID {
            if let page = try? await client.searchPage(vid, mode: .youtubeVideo),
               let resolved = page.sections.flatMap(\.cards).compactMap(\.playbackItem).first {
                return resolved
            }
        }
        let query = [item.title, item.artist].filter { !$0.isEmpty }.joined(separator: " ")
        if !query.isEmpty,
           let page = try? await client.searchPage(query, mode: .music),
           let resolved = page.sections.flatMap(\.cards).compactMap(\.playbackItem).first {
            return resolved
        }
        return item
    }

    func resolvePlayableItems(_ items: [PlayableItem]) async -> [PlayableItem] {
        guard items.contains(where: { mediaPath(for: $0) == nil && !offline.isAvailableOffline($0) }) else {
            return items
        }
        var output = items
        for i in output.indices where mediaPath(for: output[i]) == nil && !offline.isAvailableOffline(output[i]) {
            output[i] = await resolvePlayableItem(output[i])
        }
        return output
    }

    func contentArtwork(_ path: MediaPath?) async -> UIImage? {
        guard let path else { return nil }
        return await artworkService?.image(for: path, tier: .hero)
    }

    func artworkSeed(for path: MediaPath) async -> SRGBColor? {
        await artworkService?.seed(for: path, tier: .thumbnail)
    }

    func toggle() {
        isPlaying || mediaTransition != nil ? pause() : resume()
    }

    func resume() {
        guard current != nil else { return }
        guard mediaTransition == nil else { return }
        waitingForAutoplay = false
        guard decks.hasPlayableItem, !retryMediaAccess, playbackError == nil else {
            startCurrent(from: positionSec)
            return
        }
        if podcastFinished || decks.hasReachedEnd {
            startCurrent(from: 0)
            return
        }
        session.activate()
        resetListeningClock()
        decks.setPlaybackRate(Float(effectivePlaybackSpeed), isPodcast: isPodcast)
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
        if djSession.isActive {
            djSession.transitionPhase = .idle
            djSession.transitionTargetQueueID = nil
            djSession.transitionAtSec = nil
        }
        waitingForRadio = false
        waitingForAutoplay = false
        isPlaying = false
        publishProgress()
        publishStateToServer()
    }

    func stop() {
        checkpointPodcastProgress()
        cancelSleepTimer()
        hasPodcastProgress = false
        podcastFinished = false
        podcastEndSeekPosition = nil
        pendingPagePlayback = nil
        mediaTransition?.cancel()
        mediaTransition = nil
        retryMediaAccess = false
        clearRadio()
        resetAutoplay()
        stopDjSilentlyIfActive()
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
        if socket != nil { publishStateToServer() }
    }

    func next() {
        if let id = decks.activeListeningID {
            finishListening(id: id, duration: decks.durationSec, skipped: true)
        }
        if djSession.isActive, let outgoing = current {
            djSession.recordHeard(outgoing)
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
            guard decks.hasPlayableItem,
                  let bounded = PodcastPolicy.progressPosition(max(0, target), duration: durationSec ?? 0) else {
                return
            }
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
        if djSession.isActive {
            djSession.transitionPhase = .idle
            djSession.transitionTargetQueueID = nil
            djSession.transitionAtSec = nil
        }
        decks.seek(to: target)
        positionSec = target
        checkpointPodcastProgress()
        publishProgress()
        publishStateToServer()
    }

    func setShuffled(_ shuffled: Bool) {
        queue.setShuffled(shuffled)
        applyCurrentLoudnessGain()
        queueDidChange()
    }

    func request(_ item: PlayableItem, playNext: Bool) {
        guard item.isPlayable else { return }
        if djSession.isActive {
            let nextIdx = djSession.currentIndex + 1
            let beforeID = playNext && djSession.route.indices.contains(nextIdx)
                ? djSession.route[nextIdx].queueID
                : nil
            Task { [weak self] in
                guard let self else { return }
                let resolved = await self.resolvePlayableItem(item)
                do {
                    try await self.placeInDjRoute(tracks: [resolved], beforeQueueID: beforeID)
                } catch {
                    Log.dj.error("DJ route placement failed: \(error.localizedDescription, privacy: .public)")
                }
            }
            return
        }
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

    @discardableResult
    func moveUpcoming(_ id: UUID, before beforeID: UUID?) -> Bool {
        guard queue.moveUpcoming(id, before: beforeID) else { return false }
        queueDidChange()
        return true
    }

    func swapUpcoming(_ first: UUID, _ second: UUID) {
        guard queue.swapUpcoming(first, second) else { return }
        queueDidChange()
    }

    func queueDidChange() {
        refillAutoplayWhenNeeded()
        if let pendingCrossfade, repeatMode == .one || pendingCrossfade != queue.nextOccurrence?.id {
            decks.discardCrossfade()
            self.pendingCrossfade = nil
            isCrossfading = false
            if djSession.isActive {
                djSession.transitionPhase = .idle
                djSession.transitionTargetQueueID = nil
                djSession.transitionAtSec = nil
            }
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
        requestLookaheadLoudness()
        if djSession.isActive {
            syncDjRouteFromQueue()
        }
        publishStateToServer()
    }

    // MARK: - Track Change & Asset Resolution

    func startCurrent(from requestedStart: Double? = nil, autoPause: Bool = false) {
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
        if djSession.isActive {
            djSession.currentQueueID = occurrence.queueID
            djSession.transitionPhase = .idle
            djSession.transitionTargetQueueID = nil
            djSession.transitionAtSec = nil
            djRefinedTransitionPair = nil
        }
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
                self.offline.updateMediaAccess(access)
                guard let asset = self.asset(for: item) else {
                    self.playbackError = "This track is unavailable."
                    self.publishStateToServer()
                    return
                }
                self.playCurrent(occurrence, asset: asset, from: self.positionSec, autoPause: autoPause)
            }
            return
        }
        playCurrent(occurrence, asset: asset, from: startSec, autoPause: autoPause)
    }

    func playCurrent(
        _ occurrence: QueueOccurrence,
        asset: AVAsset,
        from startSec: Double,
        autoPause: Bool = false
    ) {
        let item = occurrence.item
        isPlaying = !autoPause
        if !autoPause { session.activate() }

        let run = listeningRun(for: occurrence, asset: asset)
        retryListeningRun = nil
        pendingCrossfade = nil
        isCrossfading = false
        crossfadeOutgoingEnded = false
        let speed = Float(item.kind == "podcast_episode" ? preferences.podcastSpeed : preferences.musicSpeed)
        decks.setPlaybackRate(speed, isPodcast: item.kind == "podcast_episode")
        let gain = loudnessLinearGain(for: item)
        decks.play(
            asset: asset,
            startAt: startSec,
            listeningID: run?.id,
            loudnessLinearGain: gain,
            isPodcast: item.kind == "podcast_episode"
        )
        if autoPause {
            decks.pause()
        }
        if let run { listeningRuns[run.id] = run }
        publishNowPlaying(for: item)

        if let trackID = offline.heldTrackID(for: item) { offline.markPlayed(trackID) }
        refreshCommandAvailability()
        preloadUpNext()
        publishStateToServer()
        refillRadioWhenNeeded()
        requestLookaheadLoudness()
        if djSession.isActive {
            syncDjWorkRunway()
            refineUpcomingTransitionIfNeeded()
        }
    }

    func asset(for item: PlayableItem) -> AVAsset? {
        if let trackID = offline.heldTrackID(for: item), let local = offline.localURL(for: trackID) {
            Log.playback.info("\(item.id, privacy: .public) plays from its download")
            return AVURLAsset(url: local)
        }
        guard let path = mediaPath(for: item), let url = mediaAccess?.url(for: path) else { return nil }
        return AVURLAsset(url: url)
    }

    func mediaPath(for item: PlayableItem) -> MediaPath? {
        item.streamURL.flatMap { $0.hasPrefix(MediaAccess.prefix) ? $0 : nil }
            ?? item.radioRef.map { MediaAccess.prefix + $0 }
    }

    func preloadUpNext() {
        guard !decks.isFading else { return }
        let next = repeatMode == .one ? nil : queue.upNext
        let asset = next.flatMap(asset(for:))
        let gain = next.map { loudnessLinearGain(for: $0) } ?? 1.0
        decks.preload(
            asset: asset,
            loudnessLinearGain: gain,
            isPodcast: next?.kind == "podcast_episode"
        )
    }

    func publishNowPlaying(for item: PlayableItem) {
        guard let artworkService else { return }
        let artworkURL = item.artworkURL.flatMap { artworkService.url(for: $0, tier: .hero) }
            ?? item.artworkURL.flatMap { connection?.resolve($0) }
        nowPlaying.publish(
            item: item,
            durationSec: durationSec,
            positionSec: positionSec,
            rate: isPlaying ? effectivePlaybackSpeed : 0,
            artworkURL: artworkURL,
            artworkService: artworkService
        )
    }

    func publishProgress() {
        nowPlaying.updatePlaybackProgress(
            positionSec: positionSec,
            rate: isPlaying ? effectivePlaybackSpeed : 0
        )
    }

    func refreshCommandAvailability() {
        commands.updateAvailability(
            hasNext: queue.upNext != nil,
            hasPrevious: queue.count > 1,
            isPodcast: isPodcast
        )
    }

    func beginCrossfadeToNext() {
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
        let gain = loudnessLinearGain(for: next.item)
        decks.crossfade(
            to: asset,
            duration: crossfadeSeconds,
            listeningID: run?.id,
            incomingLoudnessLinearGain: gain
        )
    }
}
