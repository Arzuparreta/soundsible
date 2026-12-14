import Foundation
import SoundsibleContract
import XCTest
@testable import SoundsibleCore

final class LyricsDocumentTests: XCTestCase {
    func testRichWordGroupingAndSegmentFillWithOffset() throws {
        let json = #"""
        {
          "status": "ready",
          "lines": [{"time": 10.0, "text": "Hello world"}],
          "plain": "Hello world",
          "instrumental": false,
          "credit": "Station",
          "timing_safe": true,
          "synced_duration": 180.0,
          "offset_ms": 200,
          "timing_editable": true,
          "enriching": true,
          "rich_synced": {
            "granularity": "syllable",
            "lines": [
              {
                "t": 10000,
                "e": 12000,
                "bg": false,
                "s": [
                  {"t": 10000, "e": 10500, "x": "Hel"},
                  {"t": 10500, "e": 11000, "x": "lo "},
                  {"t": 11000, "e": 12000, "x": "world"}
                ]
              }
            ]
          }
        }
        """#
        let response = try JSONDecoder().decode(LyricsReadResponse.self, from: Data(json.utf8))
        let doc = LyricsDocument(response)

        XCTAssertTrue(doc.enriching)
        XCTAssertTrue(doc.timingEditable)
        XCTAssertEqual(doc.displayLines.count, 1)
        let words = try XCTUnwrap(doc.displayLines[0].words)
        XCTAssertEqual(words.count, 2)
        XCTAssertEqual(words[0].segments.map(\.text), ["Hel", "lo"])
        XCTAssertTrue(words[0].trailingSpace)
        XCTAssertEqual(words[1].segments.map(\.text), ["world"])
        XCTAssertFalse(words[1].trailingSpace)

        // Offset +200ms shifts media position 10.45s to 10.25s -> halfway through "Hel" [10000, 10500].
        let fill = doc.segmentFill(words[0].segments[0], at: 10.45, mediaDuration: 180.0)
        XCTAssertEqual(fill, 0.5, accuracy: 0.01)
    }
}
