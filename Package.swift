// swift-tools-version: 5.9
import PackageDescription

let package = Package(
  name: "StickLab", platforms: [.macOS(.v14)],
  targets: [
    .target(name: "StickCore"),
    .executableTarget(name: "StickLab", dependencies: ["StickCore"]),
    .testTarget(name: "StickCoreTests", dependencies: ["StickCore"]),
  ])
