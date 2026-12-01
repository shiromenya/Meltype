// swift-tools-version: 6.0
// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Meltype Contributors

import PackageDescription

let package = Package(
    name: "MeltypeCoreKit",
    platforms: [
        .iOS(.v16),
        .macOS(.v13),
    ],
    products: [
        .library(
            name: "MeltypeCoreKit",
            targets: ["MeltypeCoreKit"]
        ),
        .executable(
            name: "MeltypeCoreSmokeRunner",
            targets: ["MeltypeCoreSmokeRunner"]
        ),
    ],
    targets: [
        .target(
            name: "CMeltypeBridge",
            path: "Sources/CMeltypeBridge",
            publicHeadersPath: "include"
        ),
        .target(
            name: "MeltypeCoreKit",
            dependencies: ["CMeltypeBridge"],
            path: "Sources/MeltypeCoreKit"
        ),
        .executableTarget(
            name: "MeltypeCoreSmokeRunner",
            dependencies: ["MeltypeCoreKit"],
            path: "Sources/MeltypeCoreSmokeRunner"
        ),
        .testTarget(
            name: "MeltypeCoreKitTests",
            dependencies: ["MeltypeCoreKit"],
            path: "Tests/MeltypeCoreKitTests"
        ),
    ]
)
