// swift-tools-version:5.10
import PackageDescription

// ClipShelf — a minimal clipboard-history shelf for macOS.
// Core behaviour mirrors what was measured in Paste 7.1 (see ../paste-app-analysis.md §6).
let package = Package(
    name: "ClipShelf",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "ClipShelf", targets: ["ClipShelf"])],
    targets: [
        .executableTarget(
            name: "ClipShelf",
            path: "Sources/ClipShelf",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("ApplicationServices"),
            ]
        ),
    ]
)
