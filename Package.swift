// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "MiluFlashBridge",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "FlashBridge", targets: ["FlashBridge"]),
        .executable(name: "BridgeRoute", targets: ["BridgeRoute"]),
        .executable(name: "BridgeChecks", targets: ["BridgeChecks"])
    ],
    targets: [
        .target(name: "BridgeCore"),
        .executableTarget(name: "FlashBridge", dependencies: ["BridgeCore"]),
        .executableTarget(name: "BridgeRoute", dependencies: ["BridgeCore"]),
        .executableTarget(name: "BridgeChecks", dependencies: ["BridgeCore"], path: "Tests/BridgeCoreTests")
    ]
)
