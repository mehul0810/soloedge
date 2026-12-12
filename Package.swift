// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SoloLedgerPrototype",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "LedgerCore", targets: ["LedgerCore"]),
        .executable(name: "SoloEdge", targets: ["SoloEdgeApp"])
    ],
    targets: [
        .target(name: "LedgerCore"),
        .executableTarget(name: "SoloEdgeApp", dependencies: ["LedgerCore"]),
        .testTarget(name: "LedgerCoreTests", dependencies: ["LedgerCore"])
    ]
)
