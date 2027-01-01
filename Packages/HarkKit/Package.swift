// swift-tools-version: 6.2
import PackageDescription

let main: [SwiftSetting] = [.defaultIsolation(MainActor.self)]

let package = Package(
    name: "HarkKit",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "HarkKit", targets: ["RunCore", "BarUI", "Launch", "RunStdout", "RunACP", "Hotkeys", "HarkConfig", "STTCore", "STTProviders", "Polish", "Audio"]),
    ],
    targets: [
        .target(name: "RunCore"),
        // Only RunCore: the bar must not know where its events come from.
        .target(name: "BarUI", dependencies: ["RunCore"], swiftSettings: main),
        .target(name: "Launch"),
        .target(name: "RunStdout", dependencies: ["RunCore", "Launch"]),
        .target(name: "RunACP", dependencies: ["RunCore", "Launch"]),
        .target(name: "Hotkeys", swiftSettings: main),
        .target(name: "HarkConfig", dependencies: ["Launch", "STTCore", "Hotkeys"]),
        .target(name: "STTCore"),
        .target(name: "STTProviders", dependencies: ["STTCore"]),
        .target(name: "Polish", dependencies: ["STTCore"]),
        .target(name: "Audio", dependencies: ["STTCore"], swiftSettings: main),
        .testTarget(name: "RunCoreTests", dependencies: ["RunCore"]),
        .testTarget(name: "BarUITests", dependencies: ["BarUI", "RunCore"], swiftSettings: main),
        .testTarget(name: "LaunchTests", dependencies: ["Launch", "RunCore", "RunStdout"]),
        // Helpers for the two below.
        .target(name: "STTTesting", dependencies: ["STTCore"], path: "Tests/STTTesting"),
        .testTarget(name: "RunACPTests", dependencies: ["RunACP", "RunCore", "Launch"]),
        .testTarget(name: "HotkeysTests", dependencies: ["Hotkeys"], swiftSettings: main),
        .testTarget(name: "STTCoreTests", dependencies: ["STTCore", "STTTesting"]),
        .testTarget(name: "STTProvidersTests", dependencies: ["STTCore", "STTProviders", "STTTesting"]),
        .testTarget(name: "PolishTests", dependencies: ["Polish", "STTCore"]),
        .testTarget(name: "AudioTests", dependencies: ["Audio", "STTTesting"], swiftSettings: main),
        .testTarget(name: "HarkConfigTests", dependencies: ["HarkConfig", "Launch", "STTCore"]),
    ]
)
