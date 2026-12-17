// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Kisa",
    platforms: [.macOS(.v15)],
    targets: [
        // Pure image algorithms (stitching, edge detection) – unit tested.
        .target(name: "KisaCore"),
        // The menu-bar app.
        .executableTarget(name: "Kisa", dependencies: ["KisaCore"]),
        .testTarget(name: "KisaCoreTests", dependencies: ["KisaCore"]),
    ],
    swiftLanguageModes: [.v5]
)
