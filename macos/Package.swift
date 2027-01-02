// swift-tools-version: 5.9
import PackageDescription

var products: [Product] = [
    .library(name: "MindmapCore", targets: ["MindmapCore"])
]

var targets: [Target] = [
    // Part of macOS
    .systemLibrary(name: "CZlib", path: "Sources/CZlib"),
    .target(
        name: "MindmapCore",
        dependencies: ["CZlib"],
        path: "Sources/MindmapCore"
    ),
    .testTarget(
        name: "MindmapCoreTests",
        dependencies: ["MindmapCore"],
        path: "Tests/MindmapCoreTests"
    )
]

#if os(macOS)
products.append(.executable(name: "MindmapMac", targets: ["MindmapMac"]))
targets.append(contentsOf: [
    // Updates from GitHub. 2.9.x is the last line of Sparkle that runs on macOS 10.15: 2.10 needs macOS 12.
    .binaryTarget(
        name: "Sparkle",
        url: "https://github.com/sparkle-project/Sparkle/releases/download/2.9.6/Sparkle-for-Swift-Package-Manager.zip",
        checksum: "8d5fb41d960b43f4a68aa14126bf62b098544ec8d191cdcc73eb14e63a8e7606"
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
    )
])
#endif

let package = Package(
    name: "MindmapMac",
    defaultLocalization: "de",
    platforms: [
        .macOS(.v10_15)
    ],
    products: products,
    targets: targets
)
