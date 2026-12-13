import Foundation

/// Per-deck DJ DSP state: stereo low-shelf EQ (`220 Hz`), Web Audio lowpass filter,
/// delay-line echo (`feedback = 0.32`), and dry/wet deck gain.
/// Designed for real-time audio rendering: no heap allocations inside `process`.
public final class DjDeckEffects {
    private static let maxEchoSeconds: Double = 2.0
    private static let maxChannels = 2

    private var sampleRate: Double
    private var channels: Int

    public var level: Double = 1.0 {
        didSet {
            if !level.isFinite { level = 1.0 }
            level = min(4.0, max(0.0, level))
        }
    }

    public var dryGain: Double = 1.0 {
        didSet {
            if !dryGain.isFinite { dryGain = 1.0 }
            dryGain = min(1.0, max(0.0, dryGain))
        }
    }

    public var echoWet: Double = 0.0 {
        didSet {
            if !echoWet.isFinite { echoWet = 0.0 }
            echoWet = min(0.5, max(0.0, echoWet))
        }
    }

    public private(set) var lowDb: Double = DjMixCurve.neutralLowDb
    public private(set) var filterHz: Double = DjMixCurve.neutralFilterHz
    public private(set) var echoDelaySeconds: Double = 0.0

    private var shelf = BiquadPair()
    private var lowpass = BiquadPair()

    private var delayBuffer: [Double]
    private var delaySamplesPerChannel: Int = 1
    private var writeFrame: Int = 0
    private var capacityFrames: Int

    public init(sampleRate: Double = 44_100, channels: Int = 2) {
        self.sampleRate = max(8_000, sampleRate)
        self.channels = min(Self.maxChannels, max(1, channels))
        self.capacityFrames = max(1, Int(ceil(self.sampleRate * Self.maxEchoSeconds)) + 1)
        self.delayBuffer = [Double](repeating: 0, count: capacityFrames * Self.maxChannels)
        recomputeShelf()
        recomputeLowpass()
    }

    public func configure(sampleRate: Double, channels: Int) {
        let clampedRate = max(8_000, sampleRate)
        let clampedCh = min(Self.maxChannels, max(1, channels))
        let rateChanged = abs(clampedRate - self.sampleRate) > 0.5
        self.sampleRate = clampedRate
        self.channels = clampedCh
        let neededFrames = max(1, Int(ceil(clampedRate * Self.maxEchoSeconds)) + 1)
        if neededFrames > capacityFrames {
            capacityFrames = neededFrames
            delayBuffer = [Double](repeating: 0, count: capacityFrames * Self.maxChannels)
            writeFrame = 0
        } else if rateChanged {
            resetDelayLine()
        }
        recomputeShelf()
        recomputeLowpass()
        recomputeDelayFrames()
    }

    public func setLowShelf(db: Double) {
        let clamped = db.isFinite ? min(18.0, max(-24.0, db)) : 0.0
        guard abs(clamped - lowDb) > 1e-4 else { return }
        lowDb = clamped
        recomputeShelf()
    }

    public func setLowpass(frequencyHz: Double) {
        let clamped = frequencyHz.isFinite ? min(22_000, max(40, frequencyHz)) : DjMixCurve.neutralFilterHz
        guard abs(clamped - filterHz) > 0.5 else { return }
        filterHz = clamped
        recomputeLowpass()
    }

    public func setEchoDelay(seconds: Double) {
        let clamped = seconds.isFinite ? min(Self.maxEchoSeconds, max(0, seconds)) : 0
        guard abs(clamped - echoDelaySeconds) > 1e-5 else { return }
        echoDelaySeconds = clamped
        recomputeDelayFrames()
    }

    public func reset() {
        lowDb = DjMixCurve.neutralLowDb
        filterHz = DjMixCurve.neutralFilterHz
        echoDelaySeconds = 0
        echoWet = 0
        dryGain = 1
        level = 1
        shelf.reset()
        lowpass.reset()
        resetDelayLine()
        recomputeShelf()
        recomputeLowpass()
    }

    /// Process interleaved stereo/mono floats in place with zero heap allocations.
    public func process(interleaved samples: UnsafeMutablePointer<Float>, frameCount: Int, channels: Int) {
        guard frameCount > 0 else { return }
        let ch = min(Self.maxChannels, max(1, channels))
        let activeShelf = abs(lowDb) > 0.01
        let activeLowpass = filterHz < min(21_999, sampleRate * 0.48)
        let activeEcho = echoDelaySeconds > 0 && echoWet > 1e-5 && delaySamplesPerChannel > 0

        for frame in 0..<frameCount {
            let base = frame * ch
            let readFrame = (writeFrame - delaySamplesPerChannel + capacityFrames) % capacityFrames
            for c in 0..<ch {
                var s = Double(samples[base + c])
                if !s.isFinite { s = 0 }
                if activeShelf { s = shelf.process(s, channel: c) }
                if activeLowpass { s = lowpass.process(s, channel: c) }
                let dryOut = s * dryGain
                if activeEcho {
                    let delayIdx = readFrame * Self.maxChannels + c
                    let delayed = delayBuffer[delayIdx]
                    let writeIdx = writeFrame * Self.maxChannels + c
                    let fed = dryOut + delayed * DjMixCurve.echoFeedback
                    delayBuffer[writeIdx] = fed.isFinite ? fed : 0
                    s = dryOut + delayed * echoWet
                } else {
                    s = dryOut
                }
                let out = s * level
                samples[base + c] = out.isFinite ? Float(max(-2.0, min(2.0, out))) : 0
            }
            if activeEcho {
                writeFrame = (writeFrame + 1) % capacityFrames
            }
        }
    }

    private func resetDelayLine() {
        for i in delayBuffer.indices {
            delayBuffer[i] = 0
        }
        writeFrame = 0
    }

    private func recomputeDelayFrames() {
        guard echoDelaySeconds > 0 else {
            delaySamplesPerChannel = 0
            return
        }
        delaySamplesPerChannel = min(capacityFrames - 1, max(1, Int((sampleRate * echoDelaySeconds).rounded())))
    }

    private func recomputeShelf() {
        let f0 = min(DjMixCurve.lowShelfHz, sampleRate * 0.45)
        let w0 = 2.0 * Double.pi * f0 / sampleRate
        let cosW = cos(w0)
        let sinW = sin(w0)
        let amplitude = pow(10.0, lowDb / 40.0)
        let alpha = sinW / (2.0 * sqrt(2.0))
        let sqrtA = sqrt(amplitude)
        let b0 = amplitude * ((amplitude + 1) - (amplitude - 1) * cosW + 2 * sqrtA * alpha)
        let b1 = 2 * amplitude * ((amplitude - 1) - (amplitude + 1) * cosW)
        let b2 = amplitude * ((amplitude + 1) - (amplitude - 1) * cosW - 2 * sqrtA * alpha)
        let a0 = (amplitude + 1) + (amplitude - 1) * cosW + 2 * sqrtA * alpha
        let a1 = -2 * ((amplitude - 1) + (amplitude + 1) * cosW)
        let a2 = (amplitude + 1) + (amplitude - 1) * cosW - 2 * sqrtA * alpha
        shelf.setCoefficients(b0: b0 / a0, b1: b1 / a0, b2: b2 / a0, a1: a1 / a0, a2: a2 / a0)
    }

    private func recomputeLowpass() {
        let nyquistLimit = max(40.0, sampleRate * 0.48)
        let f0 = min(filterHz, nyquistLimit)
        let w0 = 2.0 * Double.pi * f0 / sampleRate
        let cosW = cos(w0)
        let sinW = sin(w0)
        let q = pow(10.0, 0.7 / 20.0)
        let alpha = sinW / (2.0 * q)
        let b0 = (1.0 - cosW) / 2.0
        let b1 = 1.0 - cosW
        let b2 = (1.0 - cosW) / 2.0
        let a0 = 1.0 + alpha
        let a1 = -2.0 * cosW
        let a2 = 1.0 - alpha
        lowpass.setCoefficients(b0: b0 / a0, b1: b1 / a0, b2: b2 / a0, a1: a1 / a0, a2: a2 / a0)
    }
}

private struct BiquadPair {
    var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
    var x1L = 0.0, x2L = 0.0, y1L = 0.0, y2L = 0.0
    var x1R = 0.0, x2R = 0.0, y1R = 0.0, y2R = 0.0

    mutating func setCoefficients(b0: Double, b1: Double, b2: Double, a1: Double, a2: Double) {
        self.b0 = b0
        self.b1 = b1
        self.b2 = b2
        self.a1 = a1
        self.a2 = a2
    }

    mutating func reset() {
        x1L = 0; x2L = 0; y1L = 0; y2L = 0
        x1R = 0; x2R = 0; y1R = 0; y2R = 0
    }

    mutating func process(_ x: Double, channel: Int) -> Double {
        if channel == 0 {
            let y = b0 * x + b1 * x1L + b2 * x2L - a1 * y1L - a2 * y2L
            x2L = x1L; x1L = x
            y2L = y1L; y1L = abs(y) < 1e-30 ? 0 : y
            return y1L
        } else {
            let y = b0 * x + b1 * x1R + b2 * x2R - a1 * y1R - a2 * y2R
            x2R = x1R; x1R = x
            y2R = y1R; y1R = abs(y) < 1e-30 ? 0 : y
            return y1R
        }
    }
}
