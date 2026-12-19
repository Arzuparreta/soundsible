import AVFoundation
import Foundation
import SoundsibleContract
import SoundsibleCore

// Crossfade and DJ-mix transitions. State is shared with `DualDeckPlayer` (internal, not
// private) because a transition drives both decks.
extension DualDeckPlayer {
    func runTransition(
        to asset: AVAsset,
        plan: DjResolvedPlan,
        listeningID: UUID?,
        incomingLoudnessLinearGain: Double,
        handoverAt: Double
    ) {
        guard plan.overlapSec > 0, !isFading else { return }
        cancelRateReturn()

        let outgoingIndex = activeIndex
        let incomingIndex = 1 - activeIndex
        let outgoing = active
        let incoming = idle
        let duration = plan.overlapSec

        retireListening(at: incomingIndex)
        listeningIDs[incomingIndex] = listeningID
        loudnessGains[incomingIndex] = incomingLoudnessLinearGain
        processors[incomingIndex].setLoudnessLinearGain(incomingLoudnessLinearGain)

        let item: AVPlayerItem
        if let staged = incoming.currentItem, staged.status != .failed, Self.sameAsset(staged.asset, asset) {
            item = staged
        } else {
            item = AVPlayerItem(asset: asset)
            incoming.replaceCurrentItem(with: item)
        }
        item.audioTimePitchAlgorithm = .spectral
        if item.audioMix == nil {
            attachTap(to: item, deckIndex: incomingIndex)
        }
        if item.audioMix != nil {
            incoming.volume = 1
            processors[incomingIndex].updateMixParameters(
                dryGain: 0,
                lowDb: DjMixCurve.neutralLowDb,
                filterHz: DjMixCurve.neutralFilterHz,
                echoDelaySeconds: 0.0,
                echoWet: 0.0,
                mixActive: true
            )
        } else {
            incoming.volume = 0
        }
        deckDryGains[incomingIndex] = 0
        let generation = fadeGeneration

        fade = Task { [weak self] in
            guard await Self.waitUntilReady(item), !Task.isCancelled else {
                self?.abortTransition(incoming: incoming, outgoing: outgoing, incomingIndex: incomingIndex, generation: generation, error: item.error)
                return
            }

            if plan.inCueSec > 0.01 {
                await Self.seekPlayer(incoming, to: CMTime(seconds: plan.inCueSec, preferredTimescale: 600), tolerance: .zero)
                guard !Task.isCancelled else { return }
            }

            if item.audioMix != nil {
                incoming.volume = 1
                self?.processors[incomingIndex].updateMixParameters(
                    dryGain: 0,
                    lowDb: DjMixCurve.neutralLowDb,
                    filterHz: DjMixCurve.neutralFilterHz,
                    echoDelaySeconds: 0.0,
                    echoWet: 0.0,
                    mixActive: true
                )
            } else {
                incoming.volume = 0
            }

            let inMixSpeed = Float(max(0.5, min(2.0, plan.inSpeed)))
            incoming.playImmediately(atRate: inMixSpeed)
            guard await Self.waitUntilPlaying(incoming), !Task.isCancelled else {
                self?.abortTransition(incoming: incoming, outgoing: outgoing, incomingIndex: incomingIndex, generation: generation, error: item.error)
                return
            }

            if Self.hasEnded(outgoing) {
                incoming.volume = 1
                self?.processors[incomingIndex].resetMixEffects()
                self?.processors[outgoingIndex].resetMixEffects()
                self?.deckDryGains = [1.0, 1.0]
                self?.retireListening(at: outgoingIndex, checkNaturalEnd: true)
                self?.swapDecks()
                if let pos = Self.numericSeconds(of: incoming) { self?.onProgress?(pos) }
                self?.onCrossfadeHandover?()
                outgoing.pause()
                outgoing.replaceCurrentItem(with: nil)
                outgoing.volume = 0
                self?.fade = nil
                self?.scheduleRateReturnIfNeeded(plan: plan, on: incoming, deckIndex: incomingIndex)
                self?.onCrossfadeFinished?()
                return
            }

            let started = ContinuousClock.now
            var handedOver = false
            let step = Duration.milliseconds(16)
            let echoDelay = plan.echoDelaySec ?? 0

            while !Task.isCancelled {
                let elapsed = Double((ContinuousClock.now - started) / .milliseconds(1)) / 1000.0
                let progress = min(1.0, elapsed / duration)
                let curve = DjMixCurve.sample(progress: progress, technique: plan.technique)

                let outHasTap = outgoing.currentItem?.audioMix != nil
                let inHasTap = incoming.currentItem?.audioMix != nil
                outgoing.volume = outHasTap ? 1 : Float(curve.outGain)
                incoming.volume = inHasTap ? 1 : Float(curve.inGain)
                self?.deckDryGains[outgoingIndex] = curve.outGain
                self?.deckDryGains[incomingIndex] = curve.inGain

                self?.processors[outgoingIndex].updateMixParameters(
                    dryGain: outHasTap ? curve.outGain : 1.0,
                    lowDb: curve.outLowDb,
                    filterHz: curve.outFilterHz,
                    echoDelaySeconds: echoDelay,
                    echoWet: curve.outEchoWet,
                    mixActive: true
                )
                self?.processors[incomingIndex].updateMixParameters(
                    dryGain: inHasTap ? curve.inGain : 1.0,
                    lowDb: curve.inLowDb,
                    filterHz: curve.inFilterHz,
                    echoDelaySeconds: 0.0,
                    echoWet: 0.0,
                    mixActive: true
                )

                if !handedOver, progress >= handoverAt {
                    guard incoming.timeControlStatus == .playing, item.status == .readyToPlay else {
                        self?.abortTransition(incoming: incoming, outgoing: outgoing, incomingIndex: incomingIndex, generation: generation, error: item.error)
                        return
                    }
                    handedOver = true
                    self?.swapDecks()
                    if let pos = Self.numericSeconds(of: incoming) { self?.onProgress?(pos) }
                    self?.onCrossfadeHandover?()
                }
                if progress >= 1.0 { break }
                try? await Task.sleep(for: step)
            }

            guard !Task.isCancelled else { return }
            self?.retireListening(at: outgoingIndex, checkNaturalEnd: true)
            outgoing.pause()
            outgoing.replaceCurrentItem(with: nil)
            outgoing.volume = 0
            self?.tapTasks[outgoingIndex]?.cancel()
            self?.tapTasks[outgoingIndex] = nil
            self?.processors[outgoingIndex].resetMixEffects()
            self?.processors[incomingIndex].resetMixEffects()
            self?.deckDryGains = [1.0, 1.0]
            incoming.volume = 1
            self?.fade = nil
            self?.scheduleRateReturnIfNeeded(plan: plan, on: incoming, deckIndex: incomingIndex)
            self?.onCrossfadeFinished?()
        }
    }

    func abortTransition(
        incoming: AVPlayer,
        outgoing: AVPlayer,
        incomingIndex: Int,
        generation: Int,
        error: Error?
    ) {
        guard !Task.isCancelled, fadeGeneration == generation else { return }
        let outgoingIndex = 1 - incomingIndex
        retireListening(at: incomingIndex)
        incoming.pause()
        incoming.replaceCurrentItem(with: nil)
        incoming.volume = 0
        tapTasks[incomingIndex]?.cancel()
        tapTasks[incomingIndex] = nil
        processors[incomingIndex].resetMixEffects()
        processors[outgoingIndex].resetMixEffects()
        deckDryGains = [1.0, 1.0]
        outgoing.volume = 1
        fade = nil
        onCrossfadeFailed?(error)
    }

    func scheduleRateReturnIfNeeded(plan: DjResolvedPlan, on player: AVPlayer, deckIndex: Int) {
        let startRate = plan.inSpeed
        let targetRate = Double(desiredRate)
        guard abs(startRate - targetRate) > 1e-4,
              let mediaPos = Self.numericSeconds(of: player) else {
            player.rate = desiredRate
            return
        }
        let curve = DjRateReturn(startRate: startRate, targetRate: targetRate, startMediaSec: mediaPos)
        rateReturnTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.activeIndex == deckIndex, let now = Self.numericSeconds(of: player) else { break }
                let nextRate = Float(curve.rate(atMediaSec: now, quantized: false))
                if player.timeControlStatus == .playing {
                    player.rate = nextRate
                }
                if curve.isFinished(atMediaSec: now) { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            if !Task.isCancelled {
                self?.rateReturnTask = nil
            }
        }
    }
}
