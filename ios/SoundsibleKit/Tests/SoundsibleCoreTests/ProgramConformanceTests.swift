import Foundation
import XCTest
@testable import SoundsibleCore

final class ProgramConformanceTests: XCTestCase {
    private struct Vectors: Decodable {
        let version: Int
        let cases: [Vector]
    }

    private struct Vector: Decodable {
        let name: String
        let context: [String]
        let generated: [String]
        let queued: [String]
        let next: [String]
        let advance: Int
        let beforeStop: [String]
        let afterStop: [String]
    }

    func testSharedQueueVectors() throws {
        let root = (0..<5).reduce(URL(fileURLWithPath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        let data = try Data(contentsOf: root.appendingPathComponent("shared/contracts/program/queue-vectors.json"))
        let vectors = try JSONDecoder().decode(Vectors.self, from: data)
        XCTAssertEqual(vectors.version, 1)

        func items(_ ids: [String]) -> [PlayableItem] {
            ids.map { PlayableItem(id: $0, kind: "track", title: $0, isPlayable: true) }
        }

        for vector in vectors.cases {
            var queue = PlayQueue(items: items(vector.context))
            queue.appendGenerated(items(vector.generated))
            queue.addRequests(items(vector.queued))
            queue.playNext(items(vector.next))
            for _ in 0..<vector.advance { _ = queue.skipForward() }
            let current = queue.currentOccurrence
            XCTAssertEqual(queue.items.map(\.id), vector.beforeStop, vector.name)
            XCTAssertEqual(Set(queue.entries.map(\.id)).count, queue.count, vector.name)
            queue.replaceGenerated(with: [])
            XCTAssertEqual(queue.items.map(\.id), vector.afterStop, vector.name)
            XCTAssertEqual(queue.currentOccurrence, current, vector.name)
        }
    }
}
