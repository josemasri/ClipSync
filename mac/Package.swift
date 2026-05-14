// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "ClipSync",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "ClipSync",
            path: "Sources/ClipSync"
        )
    ]
)
