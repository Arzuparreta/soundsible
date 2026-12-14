import Foundation
import SoundsibleDesign
import XCTest

final class CustomThemePaletteTests: XCTestCase {
    private struct Fixture: Decodable {
        let vectors: [Vector]
    }

    private struct Vector: Decodable {
        let name: String
        let canvas: String
        let accent: String
        let requested_scheme: BuiltInColorScheme?
        let expected_scheme: BuiltInColorScheme
        let tokens: [String: String]
    }

    func testSharedCustomThemeVectors() throws {
        let root = (0..<5).reduce(URL(fileURLWithPath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        let data = try Data(contentsOf: root.appendingPathComponent("shared/contracts/design/custom_theme_vectors.json"))
        let vectors = try JSONDecoder().decode(Fixture.self, from: data).vectors
        XCTAssertEqual(vectors.count, 12)

        for vector in vectors {
            let derived = CustomThemeColor.deriveCustomColors(
                CustomThemeSeeds(canvas: vector.canvas, accent: vector.accent),
                scheme: vector.requested_scheme
            )
            XCTAssertEqual(derived.scheme, vector.expected_scheme, vector.name)
            let actualHex = derived.tokens.mapValues(\.hex)
            XCTAssertEqual(actualHex, vector.tokens, vector.name)
        }
    }

    func testHexNormalizationAndParsing() {
        XCTAssertEqual(CustomThemeColor.normalizeHex("172335"), "#172335")
        XCTAssertEqual(CustomThemeColor.normalizeHex(" #ABC "), "#aabbcc")
        XCTAssertNil(CustomThemeColor.normalizeHex("zzzzzz"))
        XCTAssertNil(CustomThemeColor.normalizeHex("#12345"))

        let parsed = CustomThemeColor.parseCustomColors(canvas: "fff", accent: "#78DCCA")
        XCTAssertEqual(parsed, CustomThemeSeeds(canvas: "#ffffff", accent: "#78dcca"))
        XCTAssertNil(CustomThemeColor.parseCustomColors(canvas: "not-hex", accent: "#78dcca"))
    }
}
