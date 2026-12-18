import SoundsibleDesign
import SwiftUI

/// Tints and types the system navigation and tab bars from the resolved theme:
/// once at launch and again whenever the appearance changes. Apply it below
/// `.soundsibleTheme()` and above the appearance environment values, so it
/// resolves the same theme the screens do.
struct ThemeChromeSync: ViewModifier {
    private struct Signature: Equatable {
        let isDark: Bool
        let highContrast: Bool
        let accent: SRGBColor
        let canvas: SRGBColor
    }

    private let design = DesignAppearance()

    private var signature: Signature {
        Signature(
            isDark: design.isDark,
            highContrast: design.effectiveHighContrast,
            accent: design.resolvedAccent,
            canvas: design.palette.bgBase
        )
    }

    func body(content: Content) -> some View {
        content
            .onAppear { ThemeChrome.apply(design.theme) }
            .onChange(of: signature) { _, _ in ThemeChrome.apply(design.theme) }
    }
}
