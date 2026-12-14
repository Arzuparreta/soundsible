import Foundation

public struct SRGBColor: Equatable, Hashable, Sendable {
    public let red: Int
    public let green: Int
    public let blue: Int
    public let opacity: Double

    public init(_ red: Int, _ green: Int, _ blue: Int, opacity: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.opacity = opacity
    }

    public init?(hex: String) {
        guard hex.count == 7, hex.hasPrefix("#"), let rgb = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        self.init(Int((rgb >> 16) & 255), Int((rgb >> 8) & 255), Int(rgb & 255))
    }

    public var hex: String { String(format: "#%02x%02x%02x", red, green, blue) }

    public func withOpacity(_ alpha: Double) -> Self {
        Self(red, green, blue, opacity: opacity * alpha)
    }

    public func blend(toward end: Self, by amount: Double) -> Self {
        func mix(_ start: Int, _ finish: Int) -> Int {
            Int((Double(start) + Double(finish - start) * amount).rounded())
        }
        return Self(mix(red, end.red), mix(green, end.green), mix(blue, end.blue))
    }

    var luminance: Double {
        func linear(_ channel: Int) -> Double {
            let value = Double(channel) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    func contrast(over backdrop: Self) -> Double {
        let a = luminance + 0.05
        let b = backdrop.luminance + 0.05
        return max(a, b) / min(a, b)
    }

    static func shade(_ seed: Self, toward pole: Self, fits: (Self) -> Bool) -> Self {
        if fits(seed) { return seed }
        var low = 0.0
        var high = 1.0
        var result = pole
        for _ in 0..<10 {
            let mid = (low + high) / 2
            let candidate = seed.blend(toward: pole, by: mid)
            if fits(candidate) {
                result = candidate
                high = mid
            } else {
                low = mid
            }
        }
        return result
    }
}

public struct ArtworkAccent: Equatable, Sendable {
    public let inkOnAccent: SRGBColor
    public let accent: SRGBColor
    public let accentHover: SRGBColor
    public let accentPress: SRGBColor
    public let accentInk: SRGBColor
    public let accentInkHover: SRGBColor

    public init(seed: SRGBColor, canvas: SRGBColor, isDark: Bool) {
        let (ink, paper, stage) = isDark ? DesignTokens.darkAccentBounds : DesignTokens.lightAccentBounds
        let boundary = canvas.blend(toward: ink, by: DesignTokens.accentBoundaryBlend)
        self.init(seed: seed, boundary: boundary, ink: ink, paper: paper, stage: stage)
    }

    init(seed: SRGBColor, boundary: SRGBColor, ink: SRGBColor, paper: SRGBColor, stage: SRGBColor) {
        let polarity: Double = ink.luminance > paper.luminance ? 1 : -1

        func readable(_ color: SRGBColor, ratio: Double, wash: Double) -> Bool {
            let surface = boundary.blend(toward: color, by: wash)
            return [surface, stage].allSatisfy {
                polarity * (color.luminance - $0.luminance) > 0 && color.contrast(over: $0) >= ratio
            }
        }
        func fitFill(_ color: SRGBColor) -> SRGBColor {
            SRGBColor.shade(color, toward: ink) { readable($0, ratio: 3.2, wash: 0.06) && $0.contrast(over: paper) >= 4.55 }
        }

        let fill = fitFill(seed)
        let text = SRGBColor.shade(seed, toward: ink) { readable($0, ratio: 4.5, wash: 0.09) }
        inkOnAccent = paper
        accent = fill
        accentHover = fill.blend(toward: ink, by: 0.12)
        accentPress = fitFill(fill.blend(toward: boundary, by: 0.10))
        accentInk = text
        accentInkHover = text.blend(toward: ink, by: 0.12)
    }
}
