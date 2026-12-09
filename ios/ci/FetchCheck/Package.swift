// swift-tools-version:5.9
// CI-only: runs the iPhone's on-device downloaders (ios/Glasswave/Fetch) on macOS against real sites.
import PackageDescription

let package = Package(
    name: "FetchCheck",
    platforms: [.macOS(.v14)],
    dependencies: [.package(url: "https://github.com/alexeichhorn/YouTubeKit", from: "0.4.9")],
    targets: [
        .executableTarget(name: "FetchCheck", dependencies: ["YouTubeKit"]),
    ]
)
