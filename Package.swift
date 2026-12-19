// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "IrisCore",
    platforms: [.macOS(.v14), .iOS(.v18)],
    products: [.library(name: "IrisCore", targets: ["IrisCore"])],
    targets: [
        .target(name: "IrisCore"),
        .testTarget(name: "IrisCoreTests", dependencies: ["IrisCore"])
    ]
)
