// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "MeercastKit",
    defaultLocalization: "en",
    platforms: [
        .iOS(.v18),
        .tvOS(.v18),
        // macOS only exists so `swift test` runs on a Mac without a simulator.
        .macOS(.v15),
    ],
    products: [
        .library(name: "MeercastKit", targets: ["MeercastKit"])
    ],
    targets: [
        .target(name: "MeercastKit", resources: [.process("Resources/Localizable.xcstrings")]),
        .testTarget(name: "MeercastKitTests", dependencies: ["MeercastKit"]),
    ]
)
