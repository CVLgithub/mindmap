// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MindmapMac",
    defaultLocalization: "de",
    platforms: [
        .macOS(.v10_15)
    ],
    products: [
        .library(name: "MindmapCore", targets: ["MindmapCore"]),
        .executable(name: "MindmapMac", targets: ["MindmapMac"])
    ],
    targets: [
        // Part of macOS
        .systemLibrary(name: "CZlib", path: "Sources/CZlib"),
        .target(
            name: "MindmapCore",
            dependencies: ["CZlib"],
            path: "Sources/MindmapCore"
        ),
        .executableTarget(
            name: "MindmapMac",
            dependencies: ["MindmapCore"],
            path: "Sources/MindmapMac",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("QuartzCore")
            ]
        ),
        .testTarget(
            name: "MindmapCoreTests",
            dependencies: ["MindmapCore"],
            path: "Tests/MindmapCoreTests"
        )
    ]
)
