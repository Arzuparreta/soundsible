import Foundation
import SoundsibleContract

public enum DjTechnique: String, Codable, Equatable, Hashable, Sendable {
    case longBlend = "long_blend"
    case bassSwap = "bass_swap"
    case filterBlend = "filter_blend"
    case echoCut = "echo_cut"
    case structuralFade = "structural_fade"
    case safeFade = "safe_fade"
    case direct = "direct"

    public init(_ contract: DjTransitionPlan.Technique) {
        switch contract {
        case .longBlend: self = .longBlend
        case .bassSwap: self = .bassSwap
        case .filterBlend: self = .filterBlend
        case .echoCut: self = .echoCut
        case .structuralFade: self = .structuralFade
        case .safeFade, .unknown: self = .safeFade
        }
    }

    public var isHeld: Bool {
        switch self {
        case .bassSwap, .filterBlend, .longBlend: true
        case .echoCut, .structuralFade, .safeFade, .direct: false
        }
    }
}

public struct DjMixCurvePoint: Equatable, Sendable {
    public let outGain: Double
    public let inGain: Double
    public let outLowDb: Double
    public let inLowDb: Double
    public let outFilterHz: Double
    public let inFilterHz: Double
    public let outEchoWet: Double
    public let outRateProgress: Double
}

public enum DjMixCurve {
    public static let outLowDb: [Double] = [0, 0, -4, -12, -18, -18]
    public static let inLowDb: [Double] = [-18, -18, -12, -4, 0, 0]
    public static let outFilterHz: [Double] = [22_000, 18_000, 9_000, 3_500, 1_200, 700]
    public static let inFilterHz: [Double] = [900, 1_600, 4_200, 10_000, 18_000, 22_000]
    public static let echoWet: [Double] = [0, 0.05, 0.12, 0.24, 0.32, 0.18]
    public static let lowShelfHz: Double = 220
    public static let neutralLowDb: Double = 0
    public static let neutralFilterHz: Double = 22_000
    public static let echoFeedback: Double = 0.32
    public static let crossfadeCutOffProgress: Double = 0.999

    public static func sample(progress rawProgress: Double, technique: DjTechnique) -> DjMixCurvePoint {
        let p = max(0, min(1, rawProgress.isFinite ? rawProgress : 1))
        let outGain = cos(p * (.pi / 2))
        let inGain = sin(p * (.pi / 2))
        switch technique {
        case .bassSwap:
            return DjMixCurvePoint(
                outGain: outGain,
                inGain: inGain,
                outLowDb: piecewise(outLowDb, at: p),
                inLowDb: piecewise(inLowDb, at: p),
                outFilterHz: neutralFilterHz,
                inFilterHz: neutralFilterHz,
                outEchoWet: 0,
                outRateProgress: 0
            )
        case .filterBlend:
            return DjMixCurvePoint(
                outGain: outGain,
                inGain: inGain,
                outLowDb: neutralLowDb,
                inLowDb: neutralLowDb,
                outFilterHz: logPiecewise(outFilterHz, at: p),
                inFilterHz: logPiecewise(inFilterHz, at: p),
                outEchoWet: 0,
                outRateProgress: 0
            )
        case .echoCut:
            let cut = p < crossfadeCutOffProgress
            return DjMixCurvePoint(
                outGain: cut ? 1 : 0,
                inGain: p < 0.05 ? sin((p / 0.05) * (.pi / 2)) : 1,
                outLowDb: neutralLowDb,
                inLowDb: neutralLowDb,
                outFilterHz: neutralFilterHz,
                inFilterHz: neutralFilterHz,
                outEchoWet: piecewise(echoWet, at: p),
                outRateProgress: 0
            )
        case .direct:
            return DjMixCurvePoint(
                outGain: p < 1 ? 1 : 0,
                inGain: p < 1 ? 0 : 1,
                outLowDb: neutralLowDb,
                inLowDb: neutralLowDb,
                outFilterHz: neutralFilterHz,
                inFilterHz: neutralFilterHz,
                outEchoWet: 0,
                outRateProgress: 0
            )
        case .longBlend, .structuralFade, .safeFade:
            return DjMixCurvePoint(
                outGain: outGain,
                inGain: inGain,
                outLowDb: neutralLowDb,
                inLowDb: neutralLowDb,
                outFilterHz: neutralFilterHz,
                inFilterHz: neutralFilterHz,
                outEchoWet: 0,
                outRateProgress: 0
            )
        }
    }

    public static func sample(progress rawProgress: Double, technique: DjTransitionPlan.Technique) -> DjMixCurvePoint {
        sample(progress: rawProgress, technique: DjTechnique(technique))
    }

    public static func piecewise(_ stops: [Double], at progress: Double) -> Double {
        guard stops.count >= 2 else { return stops.first ?? 0 }
        let p = max(0, min(1, progress))
        let scaled = p * Double(stops.count - 1)
        let i = min(stops.count - 2, max(0, Int(floor(scaled))))
        let frac = scaled - Double(i)
        return stops[i] + (stops[i + 1] - stops[i]) * frac
    }

    public static func logPiecewise(_ stops: [Double], at progress: Double) -> Double {
        guard stops.count >= 2 else { return stops.first ?? neutralFilterHz }
        let p = max(0, min(1, progress))
        let scaled = p * Double(stops.count - 1)
        let i = min(stops.count - 2, max(0, Int(floor(scaled))))
        let frac = scaled - Double(i)
        let a = max(20, stops[i])
        let b = max(20, stops[i + 1])
        return a * pow(b / a, frac)
    }
}
