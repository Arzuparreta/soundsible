// swift-tools-version: 6.2
import PackageDescription

// The contract and runtime also build on Linux. Only the design target uses SwiftUI.
let package = Package(
    name: "SoundsibleKit",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "SoundsibleContract", targets: ["SoundsibleContract"]),
        .library(name: "SoundsibleCore", targets: ["SoundsibleCore"]),
        .library(name: "SoundsibleDesign", targets: ["SoundsibleDesign"]),
    ],
    targets: [
        // Generated from shared/contracts by scripts/api_contract.py. Never edited by hand.
        .target(
            name: "SoundsibleContract",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "SoundsibleCore",
            dependencies: ["SoundsibleContract"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "SoundsibleDesign",
            dependencies: ["SoundsibleContract"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "SoundsibleContractTests",
            dependencies: ["SoundsibleContract"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "SoundsibleCoreTests",
            dependencies: ["SoundsibleCore", "SoundsibleContract"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "SoundsibleDesignTests",
            dependencies: ["SoundsibleDesign"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
