// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MacControl",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [.library(name: "MacControl", targets: ["MacControl"])],
    targets: [.target(name: "MacControl"), .testTarget(name: "MacControlTests", dependencies: ["MacControl"])]
)
