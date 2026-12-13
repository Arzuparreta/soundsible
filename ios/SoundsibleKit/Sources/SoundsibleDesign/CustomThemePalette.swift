import Foundation

/// Seeds chosen by the listener for Custom Theme mode (`ui_web/src/boot/customColors.js`).
public struct CustomThemeSeeds: Codable, Equatable, Hashable, Sendable {
    public var canvas: String
    public var accent: String

    public static let `default` = CustomThemeSeeds(canvas: "#172335", accent: "#78dcca")

    public init(canvas: String, accent: String) {
        self.canvas = canvas
        self.accent = accent
    }
}

public enum ThemeColorMode: String, CaseIterable, Codable, Sendable {
    case system
    case light
    case dark
    case custom

    public static let defaultMode: Self = .system

    public var builtInMode: BuiltInColorMode {
        switch self {
        case .system, .custom: .system
        case .light: .light
        case .dark: .dark
        }
    }
}

extension BuiltInColorScheme: Hashable, Codable {
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case "dark": self = .dark
        case "light": self = .light
        default: throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid scheme: \(raw)"))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(self == .dark ? "dark" : "light")
    }
}

/// Contrast-verified custom theme derivation shared with `ui_web/src/boot/customColors.js`.
public enum CustomThemeColor {
    public struct Derivation: Equatable, Sendable {
        public let scheme: BuiltInColorScheme
        public let tokens: [String: SRGBColor]
        public let palette: DesignTokens.Palette

        public static func == (lhs: Derivation, rhs: Derivation) -> Bool {
            lhs.scheme == rhs.scheme && lhs.tokens == rhs.tokens
        }
    }

    public static func normalizeHex(_ input: String?) -> String? {
        guard let input else { return nil }
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let digits = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        guard digits.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) else {
            return nil
        }
        if digits.count == 6 {
            return "#" + digits
        }
        if digits.count == 3 {
            return "#" + digits.map { "\($0)\($0)" }.joined()
        }
        return nil
    }

    public static func parseCustomColors(canvas: String?, accent: String?) -> CustomThemeSeeds? {
        guard let validCanvas = normalizeHex(canvas), let validAccent = normalizeHex(accent) else { return nil }
        return CustomThemeSeeds(canvas: validCanvas, accent: validAccent)
    }

    public static func deriveCustomColors(
        _ seeds: CustomThemeSeeds,
        scheme: BuiltInColorScheme? = nil
    ) -> Derivation {
        let valid = parseCustomColors(canvas: seeds.canvas, accent: seeds.accent) ?? .default
        let canvas = SRGBColor(hex: valid.canvas)!
        let accentSeed = SRGBColor(hex: valid.accent)!

        let dark = scheme.map { $0 == .dark } ?? (canvas.luminance < 0.179)
        let paper = SRGBColor(hex: dark ? "#000000" : "#ffffff")!
        let ink = SRGBColor(hex: dark ? "#ffffff" : "#000000")!

        func edge(_ color: SRGBColor) -> SRGBColor {
            color.blend(toward: ink, by: DesignTokens.accentBoundaryBlend)
        }

        let tintedSeed = scheme != nil
            ? canvas.blend(toward: SRGBColor(hex: dark ? "#121216" : "#f6f6f7")!, by: 0.86)
            : canvas
        let base = SRGBColor.shade(tintedSeed, toward: paper) { edge($0).contrast(over: ink) >= 7.5 }

        func surface(_ amount: Double) -> SRGBColor {
            base.blend(toward: ink, by: amount)
        }

        let boundary = edge(base)

        func readable(_ color: SRGBColor, ratio: Double = 5) -> SRGBColor {
            SRGBColor.shade(color, toward: ink) { value in
                value.contrast(over: boundary) >= ratio &&
                    (dark ? value.luminance > boundary.luminance : value.luminance < boundary.luminance)
            }
        }

        let bgRaised = surface(0.035)
        let bgElevated = surface(0.06)
        let bgInset = base.blend(toward: paper, by: 0.12)
        let bgHover = surface(0.085)
        let bgActive = surface(0.11)
        let hairline = surface(0.22)
        let hairlineStrong = readable(surface(0.22), ratio: 3.15)
        let inkSecondary = readable(surface(0.55), ratio: 6)
        let inkTertiary = readable(surface(0.43))
        let ramp = ArtworkAccent(seed: accentSeed, boundary: boundary, ink: ink, paper: paper, stage: boundary)
        let selectionBg = surface(0.20)
        let info = readable(SRGBColor(hex: dark ? "#78b6ff" : "#235b9e")!)
        let success = readable(SRGBColor(hex: dark ? "#73db94" : "#156534")!)
        let warning = readable(SRGBColor(hex: dark ? "#f5cf76" : "#765000")!)
        let danger = readable(SRGBColor(hex: dark ? "#ff857d" : "#aa251b")!)

        let tokens: [String: SRGBColor] = [
            "bg-base": base,
            "bg-raised": bgRaised,
            "bg-elevated": bgElevated,
            "bg-inset": bgInset,
            "bg-hover": bgHover,
            "bg-active": bgActive,
            "hairline": hairline,
            "hairline-strong": hairlineStrong,
            "ink-primary": ink,
            "ink-secondary": inkSecondary,
            "ink-tertiary": inkTertiary,
            "ink-on-accent": ramp.inkOnAccent,
            "accent": ramp.accent,
            "accent-hover": ramp.accentHover,
            "accent-press": ramp.accentPress,
            "accent-ink": ramp.accentInk,
            "accent-ink-hover": ramp.accentInkHover,
            "selection-bg": selectionBg,
            "info": info,
            "success": success,
            "warning": warning,
            "danger": danger,
            "ink-on-danger": paper,
        ]

        let reference = dark ? DesignTokens.dark : DesignTokens.light
        let palette = DesignTokens.Palette(
            bgBase: base,
            bgRaised: bgRaised,
            bgElevated: bgElevated,
            bgInset: bgInset,
            bgHover: bgHover,
            bgActive: bgActive,
            hairline: hairline,
            hairlineStrong: hairlineStrong,
            hairlineSoft: ink.withOpacity(0.075),
            inkPrimary: ink,
            inkSecondary: inkSecondary,
            inkTertiary: inkTertiary,
            inkOnAccent: ramp.inkOnAccent,
            accent: ramp.accent,
            accentHover: ramp.accentHover,
            accentPress: ramp.accentPress,
            accentInk: ramp.accentInk,
            accentInkHover: ramp.accentInkHover,
            accentSoft: ramp.accent.withOpacity(0.14),
            accentFaint: ramp.accent.withOpacity(0.075),
            accentGlow: ramp.accent.withOpacity(0.22),
            selectionBg: selectionBg,
            brandGold: reference.brandGold,
            info: info,
            success: success,
            downloadInk: success,
            warning: warning,
            danger: danger,
            inkOnDanger: paper,
            skeletonBase: bgRaised,
            skeletonHighlight: bgHover,
            skeletonOnRaised: bgHover,
            artworkScrim: reference.artworkScrim
        )

        return Derivation(scheme: dark ? .dark : .light, tokens: tokens, palette: palette)
    }
}
