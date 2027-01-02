// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "GraphLinkIncludeNulls",
    platforms: [
        .macOS(.v13),
        .iOS(.v16),
    ],
    targets: [
        .target(name: "GraphLinkGenerated", dependencies: []),
        .target(name: "GraphLinkGeneratedWithNulls", dependencies: []),
        .testTarget(name: "GraphLinkGeneratedTests", dependencies: ["GraphLinkGenerated", "GraphLinkGeneratedWithNulls"]),
    ]
)
