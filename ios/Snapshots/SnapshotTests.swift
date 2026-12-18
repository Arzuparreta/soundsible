import XCTest

/// Renders each catalog case in dark and light. Pixels are never compared:
/// there are no reference images. A case fails only if it cannot render.
@MainActor
final class SnapshotTests: XCTestCase {
    func testCatalog() throws {
        XCTAssertFalse(SnapshotCatalog.all.isEmpty)
        for item in SnapshotCatalog.all {
            for dark in [true, false] {
                let png = try SnapshotRenderer.render(item.view(), dark: dark)
                try SnapshotRenderer.write(png, name: item.name, dark: dark)
            }
        }
    }
}
