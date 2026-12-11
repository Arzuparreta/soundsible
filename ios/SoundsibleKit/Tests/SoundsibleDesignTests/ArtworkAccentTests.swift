import Foundation
import SoundsibleDesign
import XCTest

final class ArtworkAccentTests: XCTestCase {
    private struct Fixture: Decodable {
        let vectors: [Vector]
    }

    private struct Vector: Decodable {
        let name: String
        let seed: String
        let scheme: String
        let canvas: String
        let expected: [String: String]
    }

    func testSharedAccentVectors() throws {
        let root = (0..<5).reduce(URL(fileURLWithPath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        let data = try Data(contentsOf: root.appendingPathComponent("shared/contracts/design/accent_vectors.json"))
        for vector in try JSONDecoder().decode(Fixture.self, from: data).vectors {
            let seed = try XCTUnwrap(SRGBColor(hex: vector.seed))
            let canvas = try XCTUnwrap(SRGBColor(hex: vector.canvas))
            let ramp = ArtworkAccent(seed: seed, canvas: canvas, isDark: vector.scheme == "dark")
            XCTAssertEqual([
                "accent": ramp.accent.hex,
                "accent-hover": ramp.accentHover.hex,
                "accent-press": ramp.accentPress.hex,
                "accent-ink": ramp.accentInk.hex,
                "accent-ink-hover": ramp.accentInkHover.hex,
                "ink-on-accent": ramp.inkOnAccent.hex,
            ], vector.expected, vector.name)
        }
    }
}
