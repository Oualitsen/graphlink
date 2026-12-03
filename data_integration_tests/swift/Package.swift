// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "GraphLinkStoreTests",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "Store"),
        .executableTarget(name: "StoreTests", dependencies: ["Store"], path: "Tests/StoreTests"),
    ]
)
