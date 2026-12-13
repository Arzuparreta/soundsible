import Foundation

/// Smoothly returns an incoming deck's beatmatched tempo back to `1.0` after handover.
public struct DjRateReturn: Equatable, Sendable {
    public static let minRate = 0.92
    public static let maxRate = 1.08
    public static let defaultDuration = 8.0
    public static let rateStep = 0.0025

    public let startRate: Double
    public let targetRate: Double
    public let startMediaSec: Double
    public let durationSec: Double

    public init(
        startRate: Double,
        targetRate: Double = 1.0,
        startMediaSec: Double,
        durationSec: Double = Self.defaultDuration
    ) {
        self.startRate = Self.clampRate(startRate)
        self.targetRate = Self.clampRate(targetRate)
        self.startMediaSec = max(0, startMediaSec)
        self.durationSec = max(0.01, durationSec)
    }

    public func rate(atMediaSec mediaSec: Double, quantized: Bool = false) -> Double {
        let elapsed = max(0, mediaSec - startMediaSec)
        let raw = elapsed / durationSec
        let x = max(0, min(1, raw.isFinite ? raw : 1))
        let smooth = x * x * (3.0 - 2.0 * x)
        let rate = startRate + (targetRate - startRate) * smooth
        if quantized && !isFinished(atMediaSec: mediaSec) {
            return (rate / Self.rateStep).rounded() * Self.rateStep
        }
        return rate
    }

    public func isFinished(atMediaSec mediaSec: Double) -> Bool {
        mediaSec - startMediaSec >= durationSec
    }

    public static func clampRate(_ value: Double) -> Double {
        guard value.isFinite else { return 1.0 }
        return min(maxRate, max(minRate, value))
    }
}
