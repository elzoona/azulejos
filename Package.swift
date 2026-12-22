// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Spacegaucho",
    platforms: [.macOS(.v14)],
    products: [.library(name: "SpacegauchoCore", targets: ["SpacegauchoCore"])],
    targets: [
        .target(name: "SpacegauchoCore"),
        .testTarget(name: "SpacegauchoCoreTests", dependencies: ["SpacegauchoCore"]),
    ]
)
