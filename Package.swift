// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "LidBloom",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "LidBloom", targets: ["LidBloom"]),
    ],
    targets: [
        // Direct hardware access, lighting rules and audio processing.
        .target(
            name: "LidBloomCore",
            linkerSettings: [.linkedFramework("IOKit")]
        ),
        // SwiftUI settings, the optional menu bar item and App Intents.
        .executableTarget(
            name: "LidBloom",
            dependencies: ["LidBloomCore"]
        ),
        // Self-contained test runner (`swift run LidBloomTests`).
        // XCTest and swift-testing are only available with a full Xcode install,
        // so this keeps the project buildable and testable with the Command Line Tools alone.
        .executableTarget(
            name: "LidBloomTests",
            dependencies: ["LidBloomCore"]
        ),
    ]
)
