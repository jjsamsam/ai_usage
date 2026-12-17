// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "UsageCore",
    platforms: [.macOS(.v13), .iOS(.v17)],
    products: [.library(name: "UsageCore", targets: ["UsageCore"])],
    targets: [.target(name: "UsageCore", path: "Sources/Core"),
              .testTarget(name: "UsageCoreTests", dependencies: ["UsageCore"], path: "Tests")]
)
