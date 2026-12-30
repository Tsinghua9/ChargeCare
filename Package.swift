// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ChargeCare",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "ChargeCare", targets: ["ChargeCare"])],
    targets: [
        .target(name: "ChargeCore"),
        .target(name: "PowerBridge"),
        .target(name: "NativePower", dependencies: ["ChargeCore", "PowerBridge"]),
        .target(name: "PanelUI", dependencies: ["ChargeCore"]),
        .executableTarget(name: "ChargeCare", dependencies: ["ChargeCore", "NativePower", "PanelUI"]),
        .executableTarget(name: "Showcase", dependencies: ["ChargeCore", "PanelUI"], path: "Scripts/Showcase"),
        .testTarget(name: "ChargeCoreTests", dependencies: ["ChargeCore", "NativePower", "PanelUI"]),
    ]
)
