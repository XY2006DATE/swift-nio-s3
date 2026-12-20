// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "swift-nio-s3",
    platforms: [.macOS(.v13), .iOS(.v16), .visionOS(.v1)],
    products: [.library(name: "NIOS3Async", targets: ["NIOS3Async"])],
    dependencies: [.package(url: "https://github.com/apple/swift-nio.git", from: "2.81.0")],
    targets: [
        .target(name: "NIOS3Async", dependencies: [.product(name: "NIOCore", package: "swift-nio")]),
        .testTarget(name: "NIOS3AsyncTests", dependencies: ["NIOS3Async"])
    ]
)
