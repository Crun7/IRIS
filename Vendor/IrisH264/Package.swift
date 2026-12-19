// swift-tools-version: 5.9
import PackageDescription

// A CPU-only H.264 encoder for frames that must keep flowing while iOS has
// torn down the hardware codecs (app in the background, phone locked).
let package = Package(
    name: "IrisH264",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "IrisH264", targets: ["IrisH264"])],
    targets: [
        .target(name: "IrisH264",
                cSettings: [.define("H264E_SVC_API", to: "0"), .define("H264E_MAX_THREADS", to: "0"),
                            .unsafeFlags(["-O3", "-w"])]),
        .testTarget(name: "IrisH264Tests", dependencies: ["IrisH264"])
    ]
)
