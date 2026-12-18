#if canImport(SwiftUI)
import SwiftUI

public extension EnvironmentValues {
    @Entry var theme: Theme = .default
}

public extension Theme {
    /// A text role in Plus Jakarta Sans (JetBrains-less system mono for `mono`),
    /// scaled by Dynamic Type relative to the role's text style.
    func font(_ role: TextRole, weight: TextWeight? = nil) -> Font {
        let size = Theme.fontBaseSize(role)
        let style = role.anchor.swiftUI
        if role.isMonospaced {
            return .system(style, design: .monospaced).monospacedDigit()
        }
        let resolved = weight ?? TextWeight.standard(for: role)
        return .custom(resolved.postScriptName, size: size, relativeTo: style)
    }

    /// The animation for a motion role, or `nil` under Reduce Motion.
    func animation(_ role: MotionRole) -> Animation? {
        guard !reduceMotion else { return nil }
        let c = role.curve
        return .timingCurve(c.c1x, c.c1y, c.c2x, c.c2y, duration: c.duration)
    }

    var canvasColor: Color { canvas.swiftUIColor }
    var accentColor: Color { accent.swiftUIColor }
}

public extension TextStyleAnchor {
    var swiftUI: Font.TextStyle {
        switch self {
        case .largeTitle: .largeTitle
        case .title: .title
        case .title2: .title2
        case .title3: .title3
        case .headline: .headline
        case .body: .body
        case .callout: .callout
        case .subheadline: .subheadline
        case .footnote: .footnote
        case .caption: .caption
        case .caption2: .caption2
        }
    }
}

public extension DesignAppearance {
    /// Everything primitives need, resolved from the current environment.
    var theme: Theme {
        Theme(
            palette: palette,
            density: density,
            accent: resolvedAccent,
            accentInk: resolvedAccentInk,
            inkOnAccent: resolvedInkOnAccent,
            isDark: isDark,
            highContrast: effectiveHighContrast,
            reduceMotion: effectiveReduceMotion
        )
    }

    func font(_ role: TextRole, weight: TextWeight? = nil) -> Font {
        theme.font(role, weight: weight)
    }
}

private struct SoundsibleThemeModifier: ViewModifier {
    let paintsCanvas: Bool
    private let design = DesignAppearance()

    func body(content: Content) -> some View {
        let theme = design.theme
        content
            .environment(\.theme, theme)
            .tint(theme.accentColor)
            .font(theme.font(.body))
            .foregroundStyle(theme.palette.inkPrimary.swiftUIColor)
            .background {
                if paintsCanvas { theme.canvasColor.ignoresSafeArea() }
            }
    }
}

private struct SoundsibleCanvasModifier: ViewModifier {
    private let design = DesignAppearance()
    func body(content: Content) -> some View {
        content.background { design.palette.bgBase.swiftUIColor.ignoresSafeArea() }
    }
}

public extension View {
    /// Injects the resolved `Theme`, tints with the accent, sets the default
    /// font and ink, and paints the `bgBase` canvas behind the content. Apply it
    /// once at the root, below the custom-theme and accent environment values.
    func soundsibleTheme(paintsCanvas: Bool = true) -> some View {
        modifier(SoundsibleThemeModifier(paintsCanvas: paintsCanvas))
    }

    /// Paints `bgBase` behind a screen. Native lists hide their own grouped
    /// background with `scrollContentBackground(.hidden)` first.
    func soundsibleCanvas() -> some View {
        modifier(SoundsibleCanvasModifier())
    }
}

#if canImport(UIKit)
import UIKit

/// Tints and types the system chrome, which keeps its native behaviour and
/// Liquid Glass material. Call again when the theme changes.
@MainActor
public enum ThemeChrome {
    public static func apply(_ theme: Theme) {
        let accent = UIColor(theme.accentColor)
        let navigation = UINavigationBarAppearance()
        navigation.configureWithDefaultBackground()
        navigation.titleTextAttributes = [.font: uiFont(.semibold, .headline, 17)]
        navigation.largeTitleTextAttributes = [.font: uiFont(.bold, .largeTitle, 34)]
        let bar = UINavigationBar.appearance()
        bar.standardAppearance = navigation
        bar.scrollEdgeAppearance = navigation
        bar.compactAppearance = navigation
        bar.tintColor = accent

        let tabs = UITabBarAppearance()
        tabs.configureWithDefaultBackground()
        for layout in [tabs.stackedLayoutAppearance, tabs.inlineLayoutAppearance, tabs.compactInlineLayoutAppearance] {
            layout.normal.titleTextAttributes = [.font: uiFont(.medium, .caption2, 10)]
            layout.selected.titleTextAttributes = [.font: uiFont(.semibold, .caption2, 10), .foregroundColor: accent]
            layout.selected.iconColor = accent
        }
        let tab = UITabBar.appearance()
        tab.standardAppearance = tabs
        tab.scrollEdgeAppearance = tabs
        tab.tintColor = accent
    }

    private static func uiFont(_ weight: TextWeight, _ style: UIFont.TextStyle, _ size: CGFloat) -> UIFont {
        let base = UIFont(name: weight.postScriptName, size: size) ?? .systemFont(ofSize: size, weight: .semibold)
        return UIFontMetrics(forTextStyle: style).scaledFont(for: base)
    }
}
#endif
#endif
