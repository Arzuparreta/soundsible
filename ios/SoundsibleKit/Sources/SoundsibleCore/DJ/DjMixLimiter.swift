import Foundation

/// Soft-knee master bus limiter matching `ProgramMixLimiter.kt`.
/// Ramps threshold between `-6 dB` (active mix) and `0 dB` (idle) over `0.25s`,
/// with `8 dB` soft-knee (`6:1` ratio above knee) and hard safety clamp `-1...1`.
public final class DjMixLimiter {
    private static let activeThresholdDb = -6.0
    private static let idleThresholdDb = 0.0
    private static let rampSeconds = 0.25
    private static let kneeWidthDb = 8.0
    private static let ratio = 6.0
    private static let attackSeconds = 0.003
    private static let releaseSeconds = 0.18

    private var sampleRate: Double
    private var attackCoeff: Double = 0
    private var releaseCoeff: Double = 0
    private var envelope: Double = 0
    private var currentThresholdDb: Double = 0
    private var targetThresholdDb: Double = 0

    public init(sampleRate: Double = 44_100) {
        self.sampleRate = max(8_000, sampleRate)
        updateCoefficients()
    }

    public func configure(sampleRate: Double) {
        let clamped = max(8_000, sampleRate)
        guard abs(clamped - self.sampleRate) > 0.5 else { return }
        self.sampleRate = clamped
        updateCoefficients()
    }

    public func setMixActive(_ active: Bool) {
        targetThresholdDb = active ? Self.activeThresholdDb : Self.idleThresholdDb
    }

    public func reset() {
        envelope = 0
        currentThresholdDb = targetThresholdDb
    }

    public func process(interleaved samples: UnsafeMutablePointer<Float>, frameCount: Int, channels: Int) {
        guard frameCount > 0, channels > 0 else { return }
        let maxThresholdStep = abs(Self.activeThresholdDb - Self.idleThresholdDb) / max(1.0, sampleRate * Self.rampSeconds)
        let slope = 1.0 / Self.ratio - 1.0
        let halfKnee = Self.kneeWidthDb / 2.0

        for frame in 0..<frameCount {
            if abs(targetThresholdDb - currentThresholdDb) > 1e-6 {
                let delta = targetThresholdDb - currentThresholdDb
                if abs(delta) <= maxThresholdStep {
                    currentThresholdDb = targetThresholdDb
                } else {
                    currentThresholdDb += delta > 0 ? maxThresholdStep : -maxThresholdStep
                }
            }

            let base = frame * channels
            var peak = 0.0
            for c in 0..<channels {
                let v = Double(samples[base + c])
                if v.isFinite {
                    peak = max(peak, abs(v))
                } else {
                    samples[base + c] = 0
                }
            }

            if peak > envelope {
                envelope = attackCoeff * envelope + (1.0 - attackCoeff) * peak
            } else {
                envelope = releaseCoeff * envelope + (1.0 - releaseCoeff) * peak
            }

            let envDb = envelope > 1e-9 ? 20.0 * log10(envelope) : -180.0
            let overshoot = envDb - currentThresholdDb
            let gainDb: Double
            if overshoot <= -halfKnee {
                gainDb = 0
            } else if overshoot < halfKnee {
                let kneePos = overshoot + halfKnee
                gainDb = slope * kneePos * kneePos / (2.0 * Self.kneeWidthDb)
            } else {
                gainDb = slope * overshoot
            }

            let linearGain = gainDb < 0 ? pow(10.0, gainDb / 20.0) : 1.0
            for c in 0..<channels {
                let scaled = Double(samples[base + c]) * linearGain
                samples[base + c] = scaled.isFinite ? Float(max(-1.0, min(1.0, scaled))) : 0
            }
        }
    }

    private func updateCoefficients() {
        attackCoeff = exp(-1.0 / (sampleRate * Self.attackSeconds))
        releaseCoeff = exp(-1.0 / (sampleRate * Self.releaseSeconds))
    }
}
