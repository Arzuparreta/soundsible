import Foundation

/// Deterministic artwork and hero backdrop gradients matching `ui_web/src/lib/cover.ts`.
public struct CoverGradientStops: Equatable, Sendable {
    public let leading: SRGBColor
    public let trailing: SRGBColor

    public init(leading: SRGBColor, trailing: SRGBColor) {
        self.leading = leading
        self.trailing = trailing
    }

    public static func placeholder(seed: String) -> CoverGradientStops {
        var hue = 0
        for codeUnit in seed.utf16 {
            hue = (hue * 31 + Int(codeUnit)) % 360
        }
        return CoverGradientStops(
            leading: hslToSRGB(hue: Double(hue), saturation: 0.48, lightness: 0.30),
            trailing: hslToSRGB(hue: Double((hue + 44) % 360), saturation: 0.52, lightness: 0.19)
        )
    }

    public static func atmosphericWash(
        accent: SRGBColor,
        canvas: SRGBColor,
        isDark: Bool,
        reduceTransparency: Bool = false
    ) -> CoverGradientStops {
        if reduceTransparency {
            return CoverGradientStops(leading: canvas, trailing: canvas)
        }
        let strength = isDark ? 0.24 : 0.16
        return CoverGradientStops(
            leading: canvas.blend(toward: accent, by: strength),
            trailing: canvas
        )
    }

    static func hslToSRGB(hue: Double, saturation: Double, lightness: Double) -> SRGBColor {
        let normalizedHue = ((hue.truncatingRemainder(dividingBy: 360)) + 360).truncatingRemainder(dividingBy: 360)
        let chroma = (1 - abs(2 * lightness - 1)) * saturation
        let x = chroma * (1 - abs((normalizedHue / 60).truncatingRemainder(dividingBy: 2) - 1))
        let match = lightness - chroma / 2

        let (r1, g1, b1): (Double, Double, Double) = switch normalizedHue {
        case 0..<60: (chroma, x, 0)
        case 60..<120: (x, chroma, 0)
        case 120..<180: (0, chroma, x)
        case 180..<240: (0, x, chroma)
        case 240..<300: (x, 0, chroma)
        default: (chroma, 0, x)
        }
        return SRGBColor(
            Int(((r1 + match) * 255).rounded()),
            Int(((g1 + match) * 255).rounded()),
            Int(((b1 + match) * 255).rounded())
        )
    }
}

#if canImport(SwiftUI)
import SwiftUI

public struct CoverGradient: View {
    public enum Style {
        case placeholder(seed: String)
        case wash(accent: SRGBColor?)
    }

    private let style: Style
    private let design = DesignAppearance()

    public init(seed: String) {
        self.style = .placeholder(seed: seed)
    }

    public init(washAccent: SRGBColor?) {
        self.style = .wash(accent: washAccent)
    }

    public var body: some View {
        let stops: CoverGradientStops = switch style {
        case let .placeholder(seed):
            .placeholder(seed: seed)
        case let .wash(accent):
            accent.map {
                CoverGradientStops.atmosphericWash(
                    accent: $0,
                    canvas: design.palette.bgBase,
                    isDark: design.isDark,
                    reduceTransparency: design.reduceTransparency
                )
            } ?? CoverGradientStops(leading: design.palette.bgElevated, trailing: design.palette.bgInset)
        }
        LinearGradient(
            colors: [stops.leading.swiftUIColor, stops.trailing.swiftUIColor],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .accessibilityHidden(true)
    }
}
#endif
