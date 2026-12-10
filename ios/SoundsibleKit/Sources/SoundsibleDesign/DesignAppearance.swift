#if canImport(SwiftUI)
import SwiftUI

public struct DesignAppearance: DynamicProperty {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var size

    public init() {}

    public var isDark: Bool { scheme == .dark }

    public var palette: DesignTokens.Palette {
        if contrast == .increased {
            return isDark ? DesignTokens.highContrast : DesignTokens.lightHighContrast
        }
        return isDark ? DesignTokens.dark : DesignTokens.light
    }

    public var density: DesignTokens.Density {
        if size.isAccessibilitySize { return DesignTokens.large }
        return size > .large ? DesignTokens.normal : DesignTokens.compact
    }
}

public extension SRGBColor {
    var swiftUIColor: Color {
        Color(.sRGB, red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255, opacity: opacity)
    }
}
#endif
