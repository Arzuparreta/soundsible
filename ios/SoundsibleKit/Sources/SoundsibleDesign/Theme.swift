import Foundation

/// Named text sizes from the design tokens (`text-*`). The web sizes text by
/// these names; so does iOS, scaled by Dynamic Type through `anchor`.
public enum TextRole: String, CaseIterable, Sendable {
    case display, h1, h2, h3, title, body, label, caption, mono, nano, meter, micro, tiny

    /// Size in points for a density. The app's fonts use `DesignTokens.compact`
    /// as their base and let Dynamic Type scale it, so density never scales a
    /// font a second time.
    public func size(in density: DesignTokens.Density) -> Double {
        switch self {
        case .display: density.textDisplay
        case .h1: density.textH1
        case .h2: density.textH2
        case .h3: density.textH3
        case .title: density.textTitle
        case .body: density.textBody
        case .label: density.textLabel
        case .caption: density.textCaption
        case .mono: density.textMono
        case .nano: density.textNano
        case .meter: density.textMeter
        case .micro: density.textMicro
        case .tiny: density.textTiny
        }
    }

    /// The system text style whose Dynamic Type curve this role follows.
    public var anchor: TextStyleAnchor {
        switch self {
        case .display: .largeTitle
        case .h1: .title
        case .h2: .title2
        case .h3: .title3
        case .title: .headline
        case .body: .body
        case .label: .subheadline
        case .caption, .mono: .footnote
        case .tiny: .caption
        case .nano, .meter, .micro: .caption2
        }
    }

    public var isMonospaced: Bool { self == .mono }
}

/// The system text styles, named without importing UIKit or SwiftUI.
public enum TextStyleAnchor: String, CaseIterable, Sendable {
    case largeTitle, title, title2, title3, headline, body, callout, subheadline, footnote, caption, caption2
}

/// The weights the web ships (`fw-*`), each one bundled font file.
public enum TextWeight: Int, CaseIterable, Sendable {
    case regular = 400
    case medium = 500
    case semibold = 600
    case bold = 700

    public var postScriptName: String {
        switch self {
        case .regular: "PlusJakartaSans-Regular"
        case .medium: "PlusJakartaSans-Medium"
        case .semibold: "PlusJakartaSans-SemiBold"
        case .bold: "PlusJakartaSans-Bold"
        }
    }

    public var fileName: String { "\(postScriptName).ttf" }

    /// The weight a role carries when a primitive does not say otherwise.
    public static func standard(for role: TextRole) -> TextWeight {
        switch role {
        case .display, .h1, .h2: .bold
        case .h3, .title: .semibold
        default: .regular
        }
    }
}

/// A cubic-bezier timing curve in seconds, straight from the motion tokens.
public struct MotionCurve: Equatable, Sendable {
    public let duration: Double
    public let c1x: Double
    public let c1y: Double
    public let c2x: Double
    public let c2y: Double
}

public enum MotionRole: String, CaseIterable, Sendable {
    case micro, short, medium, surfaceEnter, surfaceExit, surfaceSettle, layout, livePulse

    public var curve: MotionCurve {
        func make(_ ms: Double, _ e: (Double, Double, Double, Double)) -> MotionCurve {
            MotionCurve(duration: ms / 1000, c1x: e.0, c1y: e.1, c2x: e.2, c2y: e.3)
        }
        switch self {
        case .micro: return make(DesignTokens.durMicro, DesignTokens.easeOut)
        case .short: return make(DesignTokens.durShort, DesignTokens.easeOut)
        case .medium: return make(DesignTokens.durMedium, DesignTokens.easeInOut)
        case .surfaceEnter: return make(DesignTokens.motionSurfaceEnterDuration, DesignTokens.motionSurfaceEnterEasing)
        case .surfaceExit: return make(DesignTokens.motionSurfaceExitDuration, DesignTokens.motionSurfaceExitEasing)
        case .surfaceSettle: return make(DesignTokens.motionSurfaceSettleDuration, DesignTokens.motionSurfaceSettleEasing)
        case .layout: return make(DesignTokens.motionLayoutDuration, DesignTokens.motionLayoutEasing)
        case .livePulse: return make(DesignTokens.motionLivePulseDuration, DesignTokens.easeInOut)
        }
    }
}

/// Palette, density, accent, type and motion for one resolved appearance.
/// Built once from the environment (`DesignAppearance.theme`) and injected by
/// `.soundsibleTheme()`; primitives read it, they never recompute it.
public struct Theme: Sendable {
    public let palette: DesignTokens.Palette
    public let density: DesignTokens.Density
    public let accent: SRGBColor
    public let accentInk: SRGBColor
    public let inkOnAccent: SRGBColor
    public let isDark: Bool
    public let highContrast: Bool
    public let reduceMotion: Bool

    public init(
        palette: DesignTokens.Palette,
        density: DesignTokens.Density,
        accent: SRGBColor? = nil,
        accentInk: SRGBColor? = nil,
        inkOnAccent: SRGBColor? = nil,
        isDark: Bool,
        highContrast: Bool = false,
        reduceMotion: Bool = false
    ) {
        self.palette = palette
        self.density = density
        self.accent = accent ?? palette.accent
        self.accentInk = accentInk ?? palette.accentInk
        self.inkOnAccent = inkOnAccent ?? palette.inkOnAccent
        self.isDark = isDark
        self.highContrast = highContrast
        self.reduceMotion = reduceMotion
    }

    /// The canvas every screen paints: `bgBase`.
    public var canvas: SRGBColor { palette.bgBase }

    public static let `default` = Theme(palette: DesignTokens.dark, density: DesignTokens.compact, isDark: true)

    /// The built-in palette for a scheme and contrast setting.
    public static func builtInPalette(isDark: Bool, highContrast: Bool) -> DesignTokens.Palette {
        switch (isDark, highContrast) {
        case (true, true): DesignTokens.highContrast
        case (true, false): DesignTokens.dark
        case (false, true): DesignTokens.lightHighContrast
        case (false, false): DesignTokens.light
        }
    }

    /// Density follows Dynamic Type and the two accessibility overrides.
    public static func resolveDensity(
        isAccessibilitySize: Bool,
        isLargerThanDefault: Bool,
        compactOverride: Bool,
        largerTapTargets: Bool
    ) -> DesignTokens.Density {
        if isAccessibilitySize { return DesignTokens.large }
        if compactOverride { return largerTapTargets ? DesignTokens.normal : DesignTokens.compact }
        if largerTapTargets { return DesignTokens.normal }
        return isLargerThanDefault ? DesignTokens.normal : DesignTokens.compact
    }

    /// Base size of a text role: the compact density, which Dynamic Type scales.
    public static func fontBaseSize(_ role: TextRole) -> Double {
        role.size(in: DesignTokens.compact)
    }

    /// Row height from the tokens, never below a tap target.
    public var rowHeight: Double { max(density.rowH, density.controlH) }
}

/// Sizes shared by `EntityHero` and its skeleton, so loading matches loaded.
public enum EntityHeroMetrics {
    public static func artworkSize(isRegular: Bool) -> Double {
        isRegular ? 176 : 148
    }
}
