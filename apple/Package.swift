// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "QuadlinkMac",
    platforms: [.macOS("26.0")],
    targets: [
        .target(name: "Zones"),
        .target(name: "QuadlinkCore", dependencies: ["Zones"]),
        .testTarget(name: "QuadlinkCoreTests", dependencies: ["QuadlinkCore", "Zones"]),
        .executableTarget(name: "QuadlinkMac", dependencies: ["Zones"]),
        .executableTarget(name: "Quadlink", dependencies: ["QuadlinkCore", "Zones"]),
        .executableTarget(name: "zones-sweep", dependencies: ["Zones"]),
    ],
    // AppKit callbacks and AVFoundation notifications predate strict concurrency checking
    swiftLanguageModes: [.v5]
)
