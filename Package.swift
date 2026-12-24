// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "Spacegaucho",
  platforms: [.macOS(.v14)],
  products: [
    .executable(name: "Spacegaucho", targets: ["Spacegaucho"]),
    .library(name: "SpacegauchoCore", targets: ["SpacegauchoCore"]),
  ],
  targets: [
    .target(name: "SpacegauchoCore"),
    .executableTarget(
      name: "Spacegaucho", dependencies: ["SpacegauchoCore"], resources: [.copy("Gaucho.svg")]),
    .testTarget(name: "SpacegauchoCoreTests", dependencies: ["SpacegauchoCore", "Spacegaucho"]),
  ]
)
