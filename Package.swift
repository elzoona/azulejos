// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "Azulejos",
  platforms: [.macOS(.v14)],
  products: [
    .executable(name: "Azulejos", targets: ["Azulejos"]),
    .library(name: "AzulejosCore", targets: ["AzulejosCore"]),
  ],
  targets: [
    .target(name: "AzulejosCore"),
    .executableTarget(
      name: "Azulejos", dependencies: ["AzulejosCore"], resources: [.copy("Gaucho.svg")]),
    .testTarget(name: "AzulejosCoreTests", dependencies: ["AzulejosCore", "Azulejos"]),
  ]
)
