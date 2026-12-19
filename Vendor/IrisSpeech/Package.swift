// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "IrisSpeech",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name:"IrisSpeech", targets:["IrisSpeech"])],
    dependencies: [
        .package(url:"https://github.com/FluidInference/FluidAudio.git",exact:"0.18.7",traits:[])
    ],
    targets: [
        .target(name:"IrisSpeech",dependencies:[.product(name:"FluidAudio",package:"FluidAudio")])
    ]
)
