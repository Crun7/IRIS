// swift-tools-version: 5.9
import PackageDescription

// Official whisper.cpp Apple build, pinned to the checksum published by the
// ggml project. Speech models are optional, user-installed assets.
let package = Package(
    name: "IrisWhisper",
    platforms: [.iOS(.v16), .macOS(.v14)],
    products: [.library(name: "whisper",targets:["whisper"])],
    targets: [
        .binaryTarget(name: "whisper",
                      url: "https://github.com/ggml-org/whisper.cpp/releases/download/b5907/whisper-b5907-xcframework.zip",
                      checksum: "2482ad38f3c8f25a0521d284c9ad3e5838aaa812f57c936f32624b9b7b1bc36c")
    ]
)
