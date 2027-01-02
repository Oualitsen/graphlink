// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "GraphLinkStoreTests",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "Store"),
        .target(name: "StoreNulls"),
        .executableTarget(name: "StoreTests", dependencies: ["Store", "StoreNulls"], path: "Tests/StoreTests"),
    ]
)
