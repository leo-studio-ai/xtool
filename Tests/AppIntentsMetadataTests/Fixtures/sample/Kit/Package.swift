// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "Kit",
    platforms: [.macOS("26.0"), .iOS("26.0")],
    products: [.library(name: "IntentKit", targets: ["IntentKit"])],
    targets: [.target(name: "IntentKit")]
)
