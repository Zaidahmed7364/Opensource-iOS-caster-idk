// swift-tools-version:5.9
import PackageDescription

// Only for testing the app's network code with `swift test` on a Mac: who gets in, who is
// turned away, and what broken input does. Sources/Connection has links to the app's files.
let package = Package(
    name: "ConnectionTests",
    platforms: [.macOS(.v13)],
    dependencies: [.package(path: "../BrowserStream")],
    targets: [
        .target(name: "Connection", dependencies: ["BrowserStream"]),
        .testTarget(name: "ConnectionTests", dependencies: ["Connection"]),
    ]
)
