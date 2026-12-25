// swift-tools-version:6.0
import PackageDescription
let package = Package(name: "LidBloomLiveTest", platforms: [.macOS(.v14)],
  targets: [
    .target(name: "LidBloomCore", linkerSettings: [.linkedFramework("IOKit")]),
    .executableTarget(name: "LidBloomLiveTest", dependencies: ["LidBloomCore"])])
