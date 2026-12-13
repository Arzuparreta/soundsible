import Foundation
import XCTest
@testable import SoundsibleContract

final class LoudnessPolicyTests: XCTestCase {
    func testSharedLoudnessGainVectors() throws {
        let path = contractsDirectory.appendingPathComponent("loudness_gain.tsv")
        let raw = try String(contentsOf: path, encoding: .utf8)
        let lines = raw.split(separator: "\n").map(String.init)
        var checked = 0

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let parts = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
            XCTAssertEqual(parts.count, 3, "Invalid row: \(line)")
            let lufs = parseNumber(parts[0])
            let peak = parseNumber(parts[1])
            let expected = Double(parts[2])!
            let actual = LoudnessPolicy.levelGainDb(lufs: lufs, peakDbtp: peak)
            XCTAssertEqual(actual, expected, accuracy: 1e-6, "Row: \(line)")
            checked += 1
        }

        XCTAssertGreaterThanOrEqual(checked, 10)
    }

    private func parseNumber(_ token: String) -> Double {
        switch token {
        case "NaN": return .nan
        case "Infinity": return .infinity
        case "-Infinity": return -.infinity
        default: return Double(token)!
        }
    }
}
