// swift-tools-version:5.9
import PackageDescription

// Only for testing the screen sharing code with `swift test` on a Mac. The app is built from project.yml.
let package = Package(
    name: "ScreenShare",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "ScreenShare", path: ".", exclude: ["ScreenShare/SampleHandler.swift"], sources: [
            "ScreenShare", "AnyCam/Protocol", "AnyCam/Encoder", "AnyCam/Network/HostConnection.swift",
        ]),
        .testTarget(name: "ScreenShareTests", dependencies: ["ScreenShare"], path: "ScreenShareTests"),
    ]
)
