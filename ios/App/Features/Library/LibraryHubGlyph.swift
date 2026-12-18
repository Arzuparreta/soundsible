import SoundsibleDesign
import SwiftUI

/// One destination on the Library hub.
struct LibraryHubEntry: Identifiable {
    let id: String
    let title: String
    let route: Route

    var glyph: LibraryHubGlyph {
        switch id {
        case "all-tracks": .songs
        case "albums": .icon(.album)
        case "artists": .icon(.artist)
        case "playlists": .icon(.playlist)
        case "favourites": .icon(.heart)
        case "bookmarks": .icon(.pin)
        case "podcasts": .podcasts
        case "offline": .icon(.download)
        case "radio": .live
        default: .icon(.play)
        }
    }

    /// The web's order: the collection, then the rest.
    static func rank(_ id: String) -> Int {
        ["all-tracks", "albums", "artists", "playlists", "favourites", "bookmarks", "podcasts", "offline", "recently-played", "radio"]
            .firstIndex(of: id) ?? 100
    }
}

/// A destination glyph: a product icon, or one of the web's navigation glyphs
/// that the generated icon set does not carry (songs, podcasts, live).
enum LibraryHubGlyph {
    case icon(SoundsibleIcon)
    case songs
    case podcasts
    case live
}

struct LibraryHubGlyphView: View {
    let glyph: LibraryHubGlyph
    var size: CGFloat

    var body: some View {
        switch glyph {
        case let .icon(icon):
            IconView(icon, size: size)
        case .songs:
            NavGlyph(kind: .songs).stroke(style: stroke).frame(width: size, height: size)
        case .podcasts:
            NavGlyph(kind: .podcasts).stroke(style: stroke).frame(width: size, height: size)
        case .live:
            NavGlyph(kind: .live).stroke(style: stroke).frame(width: size, height: size)
        }
    }

    /// The web draws these on a 24 box with a 2 px stroke.
    private var stroke: StrokeStyle {
        StrokeStyle(lineWidth: size / 12, lineCap: .round, lineJoin: .round)
    }
}

/// The three SVG glyphs of `primaryNavigation.tsx`, on the same 24 box.
private struct NavGlyph: Shape {
    enum Kind { case songs, podcasts, live }
    let kind: Kind

    func path(in rect: CGRect) -> Path {
        let k = min(rect.width, rect.height) / 24
        func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: rect.minX + x * k, y: rect.minY + y * k) }
        var path = Path()
        func arc(center: (Double, Double), radius: Double, from: Double, to: Double) {
            let steps = 48
            for step in 0...steps {
                let angle = (from + (to - from) * Double(step) / Double(steps)) * .pi / 180
                let p = point(center.0 + radius * cos(angle), center.1 + radius * sin(angle))
                if step == 0 { path.move(to: p) } else { path.addLine(to: p) }
            }
        }
        func circle(_ cx: Double, _ cy: Double, _ r: Double) {
            path.addEllipse(in: CGRect(x: rect.minX + (cx - r) * k, y: rect.minY + (cy - r) * k, width: 2 * r * k, height: 2 * r * k))
        }
        switch kind {
        case .songs:
            path.move(to: point(9, 18)); path.addLine(to: point(9, 5)); path.addLine(to: point(20, 3)); path.addLine(to: point(20, 16))
            path.move(to: point(9, 8)); path.addLine(to: point(20, 6))
            path.addEllipse(in: CGRect(x: rect.minX + 3 * k, y: rect.minY + 16 * k, width: 6 * k, height: 4 * k))
            path.addEllipse(in: CGRect(x: rect.minX + 14 * k, y: rect.minY + 14 * k, width: 6 * k, height: 4 * k))
        case .podcasts:
            circle(12, 11, 1.2)
            arc(center: (12, 11.97), radius: 7.8, from: 45, to: -225)
            arc(center: (12, 11.5), radius: 4.6, from: 45.9, to: -225.9)
            path.move(to: point(12, 14.5)); path.addLine(to: point(12, 21))
        case .live:
            arc(center: (12, 12), radius: 5, from: -135, to: 45)
            arc(center: (12, 12), radius: 9, from: -135, to: 45)
            circle(12, 12, 2)
        }
        return path
    }
}
