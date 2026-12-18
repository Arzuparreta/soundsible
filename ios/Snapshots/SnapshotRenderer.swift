import SwiftUI
import UIKit
import XCTest

/// Renders a SwiftUI view on an iPhone-sized window and returns what the screen
/// would show. A hosted window is used rather than `ImageRenderer` because
/// lists, scroll views and navigation only draw properly in a real hierarchy.
@MainActor
enum SnapshotRenderer {
    static let size = CGSize(width: 393, height: 852)

    static var outputDirectory: URL {
        let path = ProcessInfo.processInfo.environment["SNAPSHOT_DIR"]
            ?? (NSTemporaryDirectory() as NSString).appendingPathComponent("snapshots")
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    static func render(_ view: AnyView, dark: Bool) throws -> Data {
        let style: UIUserInterfaceStyle = dark ? .dark : .light
        let root = view
            .frame(width: size.width, height: size.height, alignment: .top)
            .background(Color(uiColor: .systemBackground))
            .environment(\.colorScheme, dark ? .dark : .light)
        let controller = UIHostingController(rootView: root)
        controller.overrideUserInterfaceStyle = style
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.overrideUserInterfaceStyle = style
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.frame = window.bounds
        controller.view.layoutIfNeeded()
        // Let SwiftUI finish its first update pass before drawing.
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        controller.view.layoutIfNeeded()

        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let image = renderer.image { _ in
            window.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: true)
        }
        window.isHidden = true
        guard let png = image.pngData(), image.size.width > 0, png.count > 1000 else {
            throw SnapshotError.emptyImage
        }
        return png
    }

    static func write(_ png: Data, name: String, dark: Bool) throws {
        let dir = outputDirectory
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try png.write(to: dir.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
    }
}

enum SnapshotError: Error {
    case emptyImage
    case missingFixture(String)
}
