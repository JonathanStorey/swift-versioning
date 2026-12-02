// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "swift-versioning",
    // Floors match the first releases with `UInt128` and `Mutex`, which checksums and timestamps use.
    platforms: [
        .macOS(.v15),
        .iOS(.v18),
        .tvOS(.v18),
        .watchOS(.v11),
        .visionOS(.v2),
    ],
    products: [
        .library(name: "Versioning", targets: ["Versioning"]),
    ],
    targets: [
        .target(name: "Versioning"),
        .testTarget(
            name: "VersioningTests",
            dependencies: ["Versioning"]
        ),
    ]
)
