// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Smoke",
    platforms: [.macOS(.v14), .iOS(.v17)],
    targets: [
        .executableTarget(name: "Hello"),
        .target(name: "PreviewSample"),
    ]
)
