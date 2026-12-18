import SoundsibleDesign
import SwiftUI

/// A glyph from the web's settings icon set (`settingsIcon` in
/// `commonSettings.tsx`, `SettingsSections.tsx`), drawn from the same 24 unit
/// geometry with the web's 2 px round stroke. These section glyphs are not in
/// the generated product icon set, so they are drawn here from their paths.
struct SVGGlyph: View {
    enum Part {
        case path(String)
        case filledPath(String)
        case circle(cx: Double, cy: Double, r: Double)
        case rect(x: Double, y: Double, width: Double, height: Double, radius: Double)
        case dot(cx: Double, cy: Double)
    }

    let parts: [Part]
    var size: CGFloat

    var body: some View {
        let parts = parts
        return Canvas { context, canvasSize in
            let scale = canvasSize.width / 24
            let line = StrokeStyle(lineWidth: 2 * scale, lineCap: .round, lineJoin: .round)
            let transform = CGAffineTransform(scaleX: scale, y: scale)
            for part in parts {
                switch part {
                case let .path(d):
                    context.stroke(SVGPathData.path(d).applying(transform), with: .foreground, style: line)
                case let .filledPath(d):
                    context.fill(SVGPathData.path(d).applying(transform), with: .foreground)
                case let .circle(cx, cy, r):
                    let rect = CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r)
                    context.stroke(Path(ellipseIn: rect).applying(transform), with: .foreground, style: line)
                case let .rect(x, y, width, height, radius):
                    let rect = CGRect(x: x, y: y, width: width, height: height)
                    context.stroke(
                        Path(roundedRect: rect, cornerRadius: radius).applying(transform),
                        with: .foreground,
                        style: line
                    )
                case let .dot(cx, cy):
                    let rect = CGRect(x: cx - 1, y: cy - 1, width: 2, height: 2)
                    context.fill(Path(ellipseIn: rect).applying(transform), with: .foreground)
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// SVG path data (`M L H V C A Z`, absolute and relative) as a SwiftUI `Path`.
nonisolated enum SVGPathData {
    static func path(_ data: String) -> Path {
        var scanner = Scanner(data)
        var path = Path()
        var current = CGPoint.zero
        var start = CGPoint.zero
        var command: Character = "M"
        while let next = scanner.nextCommand(after: command) {
            command = next
            let relative = command.isLowercase
            let base: CGPoint = relative ? current : .zero
            switch command.uppercased() {
            case "M":
                guard let x = scanner.number(), let y = scanner.number() else { return path }
                current = CGPoint(x: base.x + x, y: base.y + y)
                start = current
                path.move(to: current)
                command = relative ? "l" : "L"
            case "L":
                guard let x = scanner.number(), let y = scanner.number() else { return path }
                current = CGPoint(x: base.x + x, y: base.y + y)
                path.addLine(to: current)
            case "H":
                guard let x = scanner.number() else { return path }
                current.x = base.x + x
                path.addLine(to: current)
            case "V":
                guard let y = scanner.number() else { return path }
                current.y = base.y + y
                path.addLine(to: current)
            case "C":
                guard let x1 = scanner.number(), let y1 = scanner.number(),
                      let x2 = scanner.number(), let y2 = scanner.number(),
                      let x = scanner.number(), let y = scanner.number() else { return path }
                let end = CGPoint(x: base.x + x, y: base.y + y)
                path.addCurve(
                    to: end,
                    control1: CGPoint(x: base.x + x1, y: base.y + y1),
                    control2: CGPoint(x: base.x + x2, y: base.y + y2)
                )
                current = end
            case "A":
                guard let rx = scanner.number(), scanner.number() != nil, scanner.number() != nil,
                      let large = scanner.flag(), let sweep = scanner.flag(),
                      let x = scanner.number(), let y = scanner.number() else { return path }
                let end = CGPoint(x: base.x + x, y: base.y + y)
                addArc(&path, from: current, to: end, radius: rx, large: large, sweep: sweep)
                current = end
            case "Z":
                path.closeSubpath()
                current = start
            default:
                return path
            }
        }
        return path
    }

    /// A circular SVG arc (equal radii, no rotation) as cubic segments.
    private static func addArc(
        _ path: inout Path, from p0: CGPoint, to p1: CGPoint, radius: CGFloat, large: Bool, sweep: Bool
    ) {
        let dx = p1.x - p0.x
        let dy = p1.y - p0.y
        let distance = (dx * dx + dy * dy).squareRoot()
        guard distance > 0 else { return }
        let r = max(radius, distance / 2)
        let h = max(0, r * r - distance * distance / 4).squareRoot()
        let sign: CGFloat = large != sweep ? 1 : -1
        let center = CGPoint(
            x: (p0.x + p1.x) / 2 + sign * h * (-dy / distance),
            y: (p0.y + p1.y) / 2 + sign * h * (dx / distance)
        )
        let a0 = atan2(p0.y - center.y, p0.x - center.x)
        let a1 = atan2(p1.y - center.y, p1.x - center.x)
        var delta = a1 - a0
        if sweep && delta < 0 { delta += 2 * .pi }
        if !sweep && delta > 0 { delta -= 2 * .pi }
        let segments = max(1, Int((abs(delta) / (.pi / 2)).rounded(.up)))
        let step = delta / CGFloat(segments)
        let k = 4 / 3 * tan(step / 4)
        var angle = a0
        for _ in 0..<segments {
            let next = angle + step
            let from = CGPoint(x: center.x + r * cos(angle), y: center.y + r * sin(angle))
            let to = CGPoint(x: center.x + r * cos(next), y: center.y + r * sin(next))
            path.addCurve(
                to: to,
                control1: CGPoint(x: from.x - k * r * sin(angle), y: from.y + k * r * cos(angle)),
                control2: CGPoint(x: to.x + k * r * sin(next), y: to.y - k * r * cos(next))
            )
            angle = next
        }
    }

    private nonisolated struct Scanner {
        private let characters: [Character]
        private var index = 0

        init(_ data: String) {
            characters = Array(data)
        }

        private mutating func skipSeparators() {
            while index < characters.count, characters[index] == " " || characters[index] == "," {
                index += 1
            }
        }

        /// The next command letter, or the repeated one when numbers follow.
        mutating func nextCommand(after previous: Character) -> Character? {
            skipSeparators()
            guard index < characters.count else { return nil }
            let character = characters[index]
            if character.isLetter {
                index += 1
                return character
            }
            return previous
        }

        mutating func number() -> CGFloat? {
            skipSeparators()
            let begin = index
            if index < characters.count, characters[index] == "-" || characters[index] == "+" { index += 1 }
            var seenDot = false
            while index < characters.count {
                let character = characters[index]
                if character.isNumber {
                    index += 1
                } else if character == ".", !seenDot {
                    seenDot = true
                    index += 1
                } else {
                    break
                }
            }
            guard index > begin else { return nil }
            return Double(String(characters[begin..<index])).map { CGFloat($0) }
        }

        /// An arc flag: one character, with no separator needed after it.
        mutating func flag() -> Bool? {
            skipSeparators()
            guard index < characters.count, characters[index] == "0" || characters[index] == "1" else { return nil }
            defer { index += 1 }
            return characters[index] == "1"
        }
    }
}

/// A glyph in the settings index: a product icon where the web uses one, or
/// the section's own drawing.
enum SettingsGlyph {
    case icon(SoundsibleIcon)
    case playback, appearance, library, devices, subsonic, scrobbling, account, users

    var parts: [SVGGlyph.Part]? {
        switch self {
        case .icon:
            nil
        case .playback:
            [.circle(cx: 12, cy: 12, r: 9), .path("M10 8.8l5.5 3.2-5.5 3.2z")]
        case .appearance:
            [.circle(cx: 12, cy: 12, r: 9), .filledPath("M12 3a9 9 0 0 0 0 18z")]
        case .library:
            [.path("M4 19V5a2 2 0 0 1 2-2h12v16"), .path("M6 21h12M4 19a2 2 0 0 1 2-2h12")]
        case .devices:
            [
                .rect(x: 3, y: 5, width: 12, height: 9, radius: 1.5),
                .path("M2 18h11"),
                .rect(x: 16, y: 9, width: 6, height: 11, radius: 1.5),
            ]
        case .subsonic:
            [.path("M4 12a8 8 0 0 1 8-8M4 12a8 8 0 0 0 8 8"), .path("M9 9.5v5M12 7.5v9M15 10.5v3M18 9v6")]
        case .scrobbling:
            [.path("M5 19V9M10 19V5M15 19v-7"), .path("M19 19v-4"), .path("M17 8.5l2-2 2 2")]
        case .account:
            [.circle(cx: 12, cy: 8, r: 3.5), .path("M5 20a7 7 0 0 1 14 0")]
        case .users:
            [
                .path("M16 19v-1a4 4 0 00-4-4H7a4 4 0 00-4 4v1"),
                .circle(cx: 9.5, cy: 7, r: 3),
                .path("M21 19v-1a4 4 0 00-3-3.87M16.5 4.13a4 4 0 010 7.75"),
            ]
        }
    }
}
