import Foundation
import SoundsibleContract

public struct DjTransitionProposal: Equatable, Sendable {
    public let fromKey: String
    public let transition: DjTransitionPlan

    public init(fromKey: String, transition: DjTransitionPlan) {
        self.fromKey = fromKey
        self.transition = transition
    }
}

public struct DjResolvedPlan: Equatable, Sendable {
    public var technique: DjTechnique
    public var outCueSec: Double
    public var inCueSec: Double
    public var overlapSec: Double
    public var rate: Double
    public var phaseToleranceSec: Double
    public var echoDelaySec: Double?
    public var outRate: Double
    public var rampStartSec: Double
    public var rampEndSec: Double

    public init(
        technique: DjTechnique,
        outCueSec: Double,
        inCueSec: Double,
        overlapSec: Double,
        rate: Double,
        phaseToleranceSec: Double,
        echoDelaySec: Double?,
        outRate: Double,
        rampStartSec: Double,
        rampEndSec: Double
    ) {
        self.technique = technique
        self.outCueSec = outCueSec
        self.inCueSec = inCueSec
        self.overlapSec = overlapSec
        self.rate = rate
        self.phaseToleranceSec = phaseToleranceSec
        self.echoDelaySec = echoDelaySec
        self.outRate = outRate
        self.rampStartSec = rampStartSec
        self.rampEndSec = rampEndSec
    }

    public var inSpeed: Double {
        technique.isHeld ? rate * outRate : rate
    }

    public func withoutRamp(speed: Double) -> DjResolvedPlan {
        let incoming = rate * speed
        if technique.isHeld && abs(1.0 - incoming) <= DjPlanPolicy.maxStretch - DjPlanPolicy.rateStep + 1e-6 {
            var copy = self
            copy.outRate = speed
            copy.rampStartSec = 0
            copy.rampEndSec = 0
            return copy
        }
        var copy = self
        copy.technique = technique.isHeld ? .structuralFade : technique
        copy.rate = 1.0
        copy.outRate = speed
        copy.rampStartSec = 0
        copy.rampEndSec = 0
        return copy
    }
}

public enum DjPlanPolicy {
    public static let maxStretch = 0.08
    public static let rateStep = 0.0025
    public static let confidenceThreshold = 0.35

    private struct Cycle: Hashable {
        let m: Int
        let n: Int
    }

    private static let cycles: Set<Cycle> = [
        Cycle(m: 1, n: 1), Cycle(m: 1, n: 2), Cycle(m: 2, n: 1),
        Cycle(m: 2, n: 3), Cycle(m: 3, n: 2), Cycle(m: 3, n: 4),
        Cycle(m: 4, n: 3), Cycle(m: 1, n: 3), Cycle(m: 3, n: 1),
        Cycle(m: 1, n: 4), Cycle(m: 4, n: 1),
    ]

    public static func deckRates(for plan: DjTransitionPlan) -> (outRate: Double, inRate: Double)? {
        let outRate = plan.outPlaybackRate ?? 1.0
        let inRate = plan.playbackRate * outRate
        func fits(_ speed: Double) -> Bool {
            speed.isFinite && speed > 0 && abs(1.0 - speed) <= maxStretch + 1e-9
        }
        guard fits(outRate), fits(inRate) else { return nil }
        if abs(outRate - 1.0) > 1e-6 {
            guard let ramp = plan.outRateRamp,
                  ramp.leadSeconds.isFinite, ramp.seconds.isFinite,
                  ramp.seconds > 0, ramp.seconds < ramp.leadSeconds else {
                return nil
            }
        }
        return (outRate, inRate)
    }

    public static func resolve(
        fromKey: String,
        durationSec: Double,
        proposal: DjTransitionProposal?,
        mixing: Bool
    ) -> DjResolvedPlan? {
        guard durationSec > 4.0, durationSec <= 86_400.0,
              !fromKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        if !mixing {
            return DjResolvedPlan(
                technique: .direct,
                outCueSec: durationSec,
                inCueSec: 0,
                overlapSec: 0,
                rate: 1.0,
                phaseToleranceSec: 0.005,
                echoDelaySec: nil,
                outRate: 1.0,
                rampStartSec: 0,
                rampEndSec: 0
            )
        }

        let chained = proposal?.fromKey == fromKey ? proposal?.transition : nil
        let trusted: Bool = {
            guard let t = chained,
                  t.confidence.isFinite, t.confidence >= confidenceThreshold,
                  t.inCue.isFinite, t.overlapSeconds.isFinite, t.playbackRate.isFinite,
                  let outCue = t.outCue, outCue.isFinite else {
                return false
            }
            return true
        }()

        let requested = chained?.overlapSeconds.isFinite == true ? chained!.overlapSeconds : 6.0
        let cappedRequested = trusted ? requested : min(requested, 6.0)
        let overlap = max(1.5, min(cappedRequested, durationSec * 0.25, 48.0))
        let latest = durationSec - overlap - 1.0
        guard latest > 0 else { return nil }
        let earliest = min(90.0, durationSec * 0.6, latest)
        let proposedOutCue: Double = {
            if let value = chained?.outCue, value.isFinite, value > 0 { return value }
            return latest
        }()

        let (outCue, metricSafe) = metricCuePlacement(
            proposed: proposedOutCue,
            earliest: earliest,
            latest: latest,
            transition: trusted ? chained : nil,
            overlap: overlap
        )
        let plannedTechnique = chained.map { DjTechnique($0.technique) } ?? .safeFade
        let metricFallback = trusted && plannedTechnique.isHeld && !metricSafe
        let inCue = trusted ? min(max(0.0, chained!.inCue), 86_400.0) : 0.0
        let speeds = (trusted && !metricFallback) ? chained.flatMap(deckRates(for:)) : nil
        let rateFallback = trusted && !metricFallback && plannedTechnique.isHeld && speeds == nil
        let rate = speeds != nil ? chained!.playbackRate : 1.0
        let toleranceMs = (chained?.sync?.phaseToleranceMs).flatMap { $0.isFinite && $0 != 0 ? $0 : nil } ?? 5.0
        let echoDelay: Double? = {
            guard trusted, plannedTechnique == .echoCut,
                  let d = chained?.echoDelaySeconds, d.isFinite, d > 0, d <= 2.0 else {
                return nil
            }
            return d
        }()

        let finalTechnique: DjTechnique
        if !trusted {
            finalTechnique = .safeFade
        } else if metricFallback || rateFallback {
            finalTechnique = .structuralFade
        } else if plannedTechnique == .echoCut && echoDelay == nil {
            finalTechnique = .structuralFade
        } else {
            finalTechnique = plannedTechnique
        }

        let plan = DjResolvedPlan(
            technique: finalTechnique,
            outCueSec: outCue,
            inCueSec: inCue,
            overlapSec: overlap,
            rate: rate,
            phaseToleranceSec: min(12.0, max(1.0, toleranceMs)) / 1000.0,
            echoDelaySec: echoDelay,
            outRate: 1.0,
            rampStartSec: 0,
            rampEndSec: 0
        )

        let outRate = speeds?.outRate ?? 1.0
        guard finalTechnique.isHeld, abs(outRate - 1.0) > 1e-6, let ramp = chained?.outRateRamp else {
            return plan
        }
        let start = outCue - ramp.leadSeconds
        if start < 0 {
            return plan.withoutRamp(speed: 1.0)
        }
        return DjResolvedPlan(
            technique: plan.technique,
            outCueSec: plan.outCueSec,
            inCueSec: plan.inCueSec,
            overlapSec: plan.overlapSec,
            rate: plan.rate,
            phaseToleranceSec: plan.phaseToleranceSec,
            echoDelaySec: plan.echoDelaySec,
            outRate: outRate,
            rampStartSec: start,
            rampEndSec: start + ramp.seconds
        )
    }

    public static func barSeconds(sync: DjTransitionPlan.Sync?) -> Double {
        guard let sync else { return 0 }
        if let explicit = sync.outBarSeconds {
            return explicit.isFinite && (0.2...32.0).contains(explicit) ? explicit : 0
        }
        let fourPulses = 4.0 * sync.outPeriod
        return fourPulses.isFinite && fourPulses > 0 ? fourPulses : 0
    }

    public static func metricCuePlacement(
        proposed: Double,
        earliest: Double,
        latest: Double,
        transition: DjTransitionPlan?,
        overlap: Double
    ) -> (cue: Double, metricSafe: Bool) {
        let sync = transition?.sync
        let bar = barSeconds(sync: sync)
        let fallback = placeOutCue(proposed: proposed, earliest: earliest, latest: latest, barSeconds: bar)
        guard let sync, let transition else {
            return (fallback, true)
        }
        guard sync.alignment == .bars || sync.alignment == .beats,
              let outMetre = sync.outMetre,
              let inMetre = sync.inMetre,
              let cycleBeats = sync.cycleBeats, cycleBeats.count == 2 else {
            return (fallback, false)
        }
        let m = Int(cycleBeats[0])
        let n = Int(cycleBeats[1])
        guard Double(m) == cycleBeats[0], Double(n) == cycleBeats[1],
              cycles.contains(Cycle(m: m, n: n)),
              let step = sync.relocationSeconds, step.isFinite, step > 0,
              deckRates(for: transition) != nil else {
            return (fallback, false)
        }
        let tolerance = min(0.005, sync.phaseToleranceMs / 1000.0)
        guard tolerance.isFinite, tolerance >= 0 else { return (fallback, false) }
        let left = max(earliest, outMetre.start - tolerance)
        let right = min(latest, outMetre.end - overlap + tolerance)
        guard left.isFinite, right.isFinite, left <= right,
              inMetre.start.isFinite, inMetre.end.isFinite,
              sync.outPeriod.isFinite, sync.outPeriod > 0,
              sync.inPeriod.isFinite, sync.inPeriod > 0 else {
            return (fallback, false)
        }
        let cue = placeOutCue(proposed: proposed, earliest: left, latest: right, barSeconds: step)
        let pulseRatio = sync.inPeriod * Double(n) / (sync.outPeriod * Double(m))
        guard pulseRatio.isFinite,
              abs(transition.playbackRate / pulseRatio - 1.0) * overlap <= tolerance else {
            return (fallback, false)
        }
        if sync.alignment == .bars || sync.outBarSeconds != nil || sync.inBarSeconds != nil {
            guard let inBar = sync.inBarSeconds,
                  bar > 0, inBar.isFinite, inBar > 0,
                  abs(inBar / transition.playbackRate / bar - 1.0) * overlap <= tolerance else {
                return (fallback, false)
            }
        }
        let phaseError = abs(cue - proposed - ((cue - proposed) / step).rounded() * step)
        let ok = phaseError <= tolerance
            && transition.inCue >= inMetre.start - tolerance
            && transition.inCue + overlap * transition.playbackRate <= inMetre.end + tolerance
        return (cue, ok)
    }

    public static func placeOutCue(
        proposed: Double,
        earliest: Double,
        latest: Double,
        barSeconds: Double
    ) -> Double {
        if (earliest...latest).contains(proposed) { return proposed }
        let clamped = min(latest, max(earliest, proposed))
        guard barSeconds.isFinite, (0.2...32.0).contains(barSeconds) else { return clamped }
        let moved: Double = if proposed > latest {
            proposed - ceil((proposed - latest) / barSeconds) * barSeconds
        } else {
            proposed + ceil((earliest - proposed) / barSeconds) * barSeconds
        }
        return (earliest...latest).contains(moved) ? moved : clamped
    }
}
