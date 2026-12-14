// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "JanusKit",
    platforms: [.iOS("26.0"), .macOS(.v14)],
    products: [.library(name: "JanusKit", targets: ["JanusKit"])],
    targets: [
        .target(name: "JanusKit"),
        .testTarget(name: "JanusKitTests", dependencies: ["JanusKit"]),
    ]
)
