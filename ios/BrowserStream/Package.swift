// swift-tools-version:5.9
import PackageDescription

// The parts of the app that need nothing from Apple's SDKs, so they can be
// tested on Linux, and run on any computer through demo-server.
let package = Package(
    name: "BrowserStream",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [.library(name: "BrowserStream", targets: ["BrowserStream"])],
    targets: [
        .target(name: "BrowserStream"),
        .executableTarget(name: "demo-server", dependencies: ["BrowserStream"]),
        .testTarget(name: "BrowserStreamTests", dependencies: ["BrowserStream"]),
    ]
)
