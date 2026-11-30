// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "QuadMac",
    platforms: [.macOS("26.0")],
    targets: [
        .target(name: "Zones"),
        .target(name: "QuadCore", dependencies: ["Zones"]),
        // the fixtures are read by path, as the API's are
        .testTarget(name: "QuadCoreTests", dependencies: ["QuadCore", "Zones"], exclude: ["Fixtures"]),
        .executableTarget(name: "Quad", dependencies: ["QuadCore", "Zones"]),
        .testTarget(name: "QuadTests", dependencies: ["Quad", "QuadCore"]),
        // Quad's controls on a local mock wall; it shares Quad's views by symlink
        .executableTarget(name: "QuadPlayground", dependencies: ["QuadCore", "Zones"]),
        .executableTarget(name: "zones-sweep", dependencies: ["Zones"]),
    ],
    // AppKit callbacks and AVFoundation notifications predate strict concurrency checking
    swiftLanguageModes: [.v5]
)
