// swift-tools-version: 6.2
import PackageDescription

let main: [SwiftSetting] = [.defaultIsolation(MainActor.self)]

let package = Package(
    name: "HarkKit",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "HarkKit", targets: ["RunCore", "Launch"]),
    ],
    targets: [
        .target(name: "RunCore"),
        .target(name: "Launch"),
        .testTarget(name: "RunCoreTests", dependencies: ["RunCore"]),
    ]
)
