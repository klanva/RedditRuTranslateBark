// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RedditRuTranslateBark",
    defaultLocalization: "ru",
    platforms: [
        .iOS(.v18),
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "RedditRuCore",
            targets: ["RedditRuCore"]
        )
    ],
    targets: [
        .target(
            name: "RedditRuCore",
            path: "Sources/RedditRuCore"
        ),
        .testTarget(
            name: "RedditRuCoreTests",
            dependencies: ["RedditRuCore"],
            path: "Tests/RedditRuCoreTests"
        )
    ]
)
