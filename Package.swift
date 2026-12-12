// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SoloLedgerPrototype",
    platforms: [.macOS(.v15)],
    products: [.library(name: "LedgerCore", targets: ["LedgerCore"])],
    targets: [
        .target(name: "LedgerCore"),
        .testTarget(name: "LedgerCoreTests", dependencies: ["LedgerCore"])
    ]
)
