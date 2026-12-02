// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "TempestKit",
    // macOS is listed so `swift test` runs on the Mac and in CI without a Simulator.
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "TempestKit", targets: ["TempestKit"])
    ],
    targets: [
        .target(name: "TempestKit"),
        .testTarget(name: "TempestKitTests", dependencies: ["TempestKit"]),
    ]
)
