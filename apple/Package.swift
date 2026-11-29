// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "QuadMac",
    platforms: [.macOS("26.0")],
    targets: [
        .target(name: "Zones"),
        .target(name: "QuadCore", dependencies: ["Zones"]),
        .testTarget(name: "QuadCoreTests", dependencies: ["QuadCore", "Zones"]),
        .executableTarget(name: "Quad", dependencies: ["QuadCore", "Zones"]),
        // a mockup of the next control design on local state; it shares a few views with Quad by symlink
        .executableTarget(name: "QuadPlayground", dependencies: ["QuadCore", "Zones"]),
        .executableTarget(name: "zones-sweep", dependencies: ["Zones"]),
    ],
    // AppKit callbacks and AVFoundation notifications predate strict concurrency checking
    swiftLanguageModes: [.v5]
)
