import Testing
@testable import SoundsibleDesign

@Suite struct ThemeTests {
    @Test func everyRoleResolvesAPositiveSizeInEveryDensity() {
        for role in TextRole.allCases {
            for density in [DesignTokens.compact, DesignTokens.normal, DesignTokens.large] {
                #expect(role.size(in: density) > 0)
            }
            #expect(role.size(in: DesignTokens.compact) <= role.size(in: DesignTokens.large))
        }
    }

    @Test func fontBaseUsesTheCompactDensitySoDynamicTypeDoesNotScaleTwice() {
        #expect(Theme.fontBaseSize(.body) == 15)
        #expect(Theme.fontBaseSize(.h2) == 20)
    }

    @Test func typeScaleAnchorsFollowTheSystemStyles() {
        #expect(TextRole.display.anchor == .largeTitle)
        #expect(TextRole.body.anchor == .body)
        #expect(TextRole.label.anchor == .subheadline)
        #expect(TextRole.micro.anchor == .caption2)
        #expect(Set(TextRole.allCases.map(\.anchor)).isSubset(of: Set(TextStyleAnchor.allCases)))
    }

    @Test func weightsMapToTheBundledFiles() {
        #expect(TextWeight.allCases.map(\.postScriptName) == [
            "PlusJakartaSans-Regular", "PlusJakartaSans-Medium", "PlusJakartaSans-SemiBold", "PlusJakartaSans-Bold",
        ])
        #expect(TextWeight.allCases.map(\.rawValue) == [400, 500, 600, 700])
        #expect(TextWeight.standard(for: .h2) == .bold)
        #expect(TextWeight.standard(for: .body) == .regular)
    }

    @Test func builtInPaletteFollowsSchemeAndContrast() {
        #expect(Theme.builtInPalette(isDark: true, highContrast: false).bgBase == DesignTokens.dark.bgBase)
        #expect(Theme.builtInPalette(isDark: false, highContrast: false).bgBase == DesignTokens.light.bgBase)
        #expect(Theme.builtInPalette(isDark: true, highContrast: true).inkPrimary == DesignTokens.highContrast.inkPrimary)
        #expect(Theme.builtInPalette(isDark: false, highContrast: true).inkPrimary == DesignTokens.lightHighContrast.inkPrimary)
    }

    @Test func densityFollowsDynamicTypeAndOverrides() {
        func rowH(_ a: Bool, _ l: Bool, _ c: Bool, _ t: Bool) -> Double {
            Theme.resolveDensity(isAccessibilitySize: a, isLargerThanDefault: l, compactOverride: c, largerTapTargets: t).rowH
        }
        #expect(rowH(false, false, false, false) == DesignTokens.compact.rowH)
        #expect(rowH(false, true, false, false) == DesignTokens.normal.rowH)
        #expect(rowH(true, false, true, false) == DesignTokens.large.rowH)
        #expect(rowH(false, true, true, false) == DesignTokens.compact.rowH)
        #expect(rowH(false, false, false, true) == DesignTokens.normal.rowH)
    }

    @Test func themeCanvasIsBgBaseAndAccentDefaultsToThePalette() {
        let theme = Theme(palette: DesignTokens.light, density: DesignTokens.compact, isDark: false)
        #expect(theme.canvas == DesignTokens.light.bgBase)
        #expect(theme.accent == DesignTokens.light.accent)
        let custom = Theme(palette: DesignTokens.light, density: DesignTokens.compact, accent: SRGBColor(1, 2, 3), isDark: false)
        #expect(custom.accent == SRGBColor(1, 2, 3))
    }

    @Test func rowHeightNeverDropsBelowATapTarget() {
        for density in [DesignTokens.compact, DesignTokens.normal, DesignTokens.large] {
            let theme = Theme(palette: DesignTokens.dark, density: density, isDark: true)
            #expect(theme.rowHeight >= density.controlH)
            #expect(theme.rowHeight == density.rowH)
        }
    }

    @Test func motionRolesCarryTheTokenDurationsAndCurves() {
        #expect(MotionRole.micro.curve.duration == 0.1)
        #expect(MotionRole.surfaceEnter.curve.duration == 0.3)
        #expect(MotionRole.layout.curve.duration == 0.42)
        #expect(MotionRole.short.curve.c2y == 1)
        #expect(MotionRole.allCases.allSatisfy { $0.curve.duration > 0 })
    }

    @Test func heroArtworkGrowsOnRegularWidth() {
        #expect(EntityHeroMetrics.artworkSize(isRegular: true) > EntityHeroMetrics.artworkSize(isRegular: false))
    }
}
