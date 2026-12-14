#if canImport(SwiftUI)
import SwiftUI

public extension EnvironmentValues {
    @Entry var themeColorMode: ThemeColorMode = .defaultMode
    @Entry var customThemeSeeds: CustomThemeSeeds = .default
    @Entry var customThemeScheme: BuiltInColorScheme? = nil
    @Entry var compactDensityOverride = false
    @Entry var highContrastOverride = false
    @Entry var reduceMotionOverride = false
    @Entry var largerTapTargetsOverride = false
    @Entry var designAccentSource: AccentSource = .builtInDefault
    @Entry var artworkAccentSeed: SRGBColor? = nil
}

public struct DesignAppearance: DynamicProperty {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.accessibilityReduceTransparency) private var systemReduceTransparency
    @Environment(\.themeColorMode) private var themeColorMode
    @Environment(\.customThemeSeeds) private var customThemeSeeds
    @Environment(\.customThemeScheme) private var customThemeScheme
    @Environment(\.compactDensityOverride) private var compactDensityOverride
    @Environment(\.highContrastOverride) private var highContrastOverride
    @Environment(\.reduceMotionOverride) private var reduceMotionOverride
    @Environment(\.largerTapTargetsOverride) private var largerTapTargetsOverride
    @Environment(\.designAccentSource) private var accentSource
    @Environment(\.artworkAccentSeed) private var artworkAccentSeed

    public init() {}

    public var effectiveHighContrast: Bool {
        contrast == .increased || highContrastOverride
    }

    public var effectiveReduceMotion: Bool {
        systemReduceMotion || reduceMotionOverride
    }

    public var reduceTransparency: Bool {
        systemReduceTransparency
    }

    public var customDerivation: CustomThemeColor.Derivation? {
        guard themeColorMode == .custom, !effectiveHighContrast else { return nil }
        return CustomThemeColor.deriveCustomColors(customThemeSeeds, scheme: customThemeScheme)
    }

    public var isDark: Bool {
        if let customDerivation {
            return customDerivation.scheme == .dark
        }
        switch themeColorMode {
        case .dark: return true
        case .light: return false
        case .system, .custom: return scheme == .dark
        }
    }

    public var palette: DesignTokens.Palette {
        if effectiveHighContrast {
            return isDark ? DesignTokens.highContrast : DesignTokens.lightHighContrast
        }
        if let customDerivation {
            return customDerivation.palette
        }
        return isDark ? DesignTokens.dark : DesignTokens.light
    }

    public var artworkSeed: SRGBColor? {
        artworkAccentSeed
    }

    public var artworkAccent: ArtworkAccent? {
        guard accentSource.usesArtwork(highContrast: effectiveHighContrast),
              let artworkAccentSeed else { return nil }
        return ArtworkAccent(seed: artworkAccentSeed, canvas: palette.bgBase, isDark: isDark)
    }

    public var resolvedAccent: SRGBColor {
        artworkAccent?.accent ?? palette.accent
    }

    public var resolvedAccentInk: SRGBColor {
        artworkAccent?.accentInk ?? palette.accentInk
    }

    public var resolvedInkOnAccent: SRGBColor {
        artworkAccent?.inkOnAccent ?? palette.inkOnAccent
    }

    public var density: DesignTokens.Density {
        if size.isAccessibilitySize { return DesignTokens.large }
        if compactDensityOverride {
            return largerTapTargetsOverride ? DesignTokens.normal : DesignTokens.compact
        }
        if largerTapTargetsOverride { return DesignTokens.normal }
        return size > .large ? DesignTokens.normal : DesignTokens.compact
    }
}

public extension SRGBColor {
    var swiftUIColor: Color {
        Color(.sRGB, red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255, opacity: opacity)
    }
}
#endif
