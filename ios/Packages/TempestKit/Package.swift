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
        // Tests read Contract/ and Resources/ from the source tree (#filePath),
        // so nothing is copied into a bundle.
        .testTarget(
            name: "TempestKitTests", dependencies: ["TempestKit"], exclude: ["Resources"]),
    ]
)
