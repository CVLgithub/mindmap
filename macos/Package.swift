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
        // Updates from GitHub. 2.9.x is the last line of Sparkle that runs on macOS 10.15: 2.10 needs macOS 12.
        .binaryTarget(
            name: "Sparkle",
            url: "https://github.com/sparkle-project/Sparkle/releases/download/2.9.6/Sparkle-for-Swift-Package-Manager.zip",
            checksum: "8d5fb41d960b43f4a68aa14126bf62b098544ec8d191cdcc73eb14e63a8e7606"
        ),
        .target(
            name: "MindmapCore",
            path: "Sources/MindmapCore"
        ),
        .executableTarget(
            name: "MindmapMac",
            dependencies: ["MindmapCore", "Sparkle"],
            path: "Sources/MindmapMac",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("QuartzCore"),
                // Where the app bundle has Sparkle.
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])
            ]
        ),
        .testTarget(
            name: "MindmapCoreTests",
            dependencies: ["MindmapCore"],
            path: "Tests/MindmapCoreTests"
        )
    ]
)
