// swift-tools-version: 6.2
import PackageDescription

let main: [SwiftSetting] = [.defaultIsolation(MainActor.self)]

let package = Package(
    name: "HarkKit",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "HarkKit", targets: ["RunCore", "Launch", "RunStdout", "RunACP"]),
    ],
    targets: [
        .target(name: "RunCore"),
        .target(name: "Launch"),
        .target(name: "RunStdout", dependencies: ["RunCore", "Launch"]),
        .target(name: "RunACP", dependencies: ["RunCore", "Launch"]),
        .testTarget(name: "RunCoreTests", dependencies: ["RunCore"]),
        .testTarget(name: "LaunchTests", dependencies: ["Launch", "RunCore", "RunStdout"]),
        .testTarget(name: "RunACPTests", dependencies: ["RunACP", "RunCore", "Launch"]),
    ]
)
