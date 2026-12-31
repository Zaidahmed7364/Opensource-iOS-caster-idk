// swift-tools-version:5.9
import PackageDescription

// The parts of the app that need nothing from Apple's SDKs, so they can be
// tested on Linux, and run on any computer through demo-server.
let package = Package(
    name: "StreamCore",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [.library(name: "StreamCore", targets: ["StreamCore"])],
    targets: [
        .target(name: "StreamCore"),
        .executableTarget(name: "demo-server", dependencies: ["StreamCore"]),
        .testTarget(name: "StreamCoreTests", dependencies: ["StreamCore"]),
    ]
)
