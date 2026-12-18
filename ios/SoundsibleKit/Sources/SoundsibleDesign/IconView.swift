#if canImport(SwiftUI)
import SwiftUI

/// A product glyph at a token size, tinted by the foreground style. The web's
/// 2 px stroke scales with the box, so the weight reads the same as on the web.
public struct IconView: View {
    private let icon: SoundsibleIcon
    private let size: CGFloat?
    private let design = DesignAppearance()

    public init(_ icon: SoundsibleIcon, size: CGFloat? = nil) {
        self.icon = icon
        self.size = size
    }

    public var body: some View {
        let side = size ?? design.density.iconMd
        Image(soundsibleIcon: icon)
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: side, height: side)
            .accessibilityHidden(true)
    }
}

/// A glyph that is either a product icon or, only where iOS shows its own
/// affordance, an SF Symbol.
public enum DesignGlyph: Sendable, Equatable {
    case icon(SoundsibleIcon)
    case system(String)
}

struct GlyphView: View {
    let glyph: DesignGlyph
    var size: CGFloat? = nil

    var body: some View {
        switch glyph {
        case let .icon(icon):
            IconView(icon, size: size)
        case let .system(name):
            Image(systemName: name)
                .font(size.map { .system(size: $0, weight: .semibold) } ?? .body.weight(.semibold))
                .accessibilityHidden(true)
        }
    }
}
#endif
