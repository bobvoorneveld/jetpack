// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "Jetpack", platforms: [.macOS(.v15)], targets: [
  .target(name: "Jetpack", path: ".", exclude: ["App", "JetpackTests", "Jetpack.xcodeproj", "Resources", "README.md"], sources: ["Features", "Core"]),
  .testTarget(name: "JetpackTests", dependencies: ["Jetpack"], path: "JetpackTests")
], swiftLanguageModes: [.v5])
