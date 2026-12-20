// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "UsageWidget",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "UsageCore"),
        .executableTarget(name: "UsageWidgetApp", dependencies: ["UsageCore"]),
        .executableTarget(
            name: "UsageWidgetExtension",
            dependencies: ["UsageCore"],
            swiftSettings: [.unsafeFlags(["-application-extension"])],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"])]
        ),
        .executableTarget(name: "usage-probe", dependencies: ["UsageCore"]),
        // Plain executable instead of a test target: `swift test` cannot run tests without full Xcode.
        .executableTarget(name: "usage-selftest", dependencies: ["UsageCore"], path: "Tests/SelfTest"),
    ],
    swiftLanguageModes: [.v5]
)
