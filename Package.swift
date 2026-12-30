// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CleanMyApp",
    platforms: [.macOS(.v14)],
    targets: [
        // Scanning, rules, and deletion. No UI, no third-party code.
        .target(name: "CleanCore"),
        // The SwiftUI app.
        .executableTarget(name: "CleanMyApp", dependencies: ["CleanCore"]),
        // Read-only command that prints what a scan finds. It cannot delete.
        .executableTarget(name: "scan-report", dependencies: ["CleanCore"]),
        .testTarget(name: "CleanCoreTests", dependencies: ["CleanCore"], resources: [.copy("Fixtures")]),
    ]
)
