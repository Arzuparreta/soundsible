import AVFoundation
import Foundation
import SoundsibleContract
import SoundsibleCore

extension PlaybackController {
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
        dj.waiting = false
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
        dj.waiting = false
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
        let wasWaitingForDj = dj.waiting
        dj.waiting = false
        let outgoing = current
        guard queue.skipForward() != nil else {
            if dj.isActive {
                if wasWaitingForDj || (!isPlaying && decks.hasReachedEnd) {
                    dj.waiting = true
                    dj.route.refillAfterEnded()
                } else {
                    dj.route.refillWhenNeeded()
                }
            }
            return
        }
        if let id = decks.activeListeningID {
            listening.finish(id: id, duration: decks.durationSec, skipped: true)
        }
        if dj.isActive, let outgoing {
            dj.session.recordHeard(outgoing)
        }
        startCurrent()
    }

    func previous() {
        dj.waiting = false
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
}
