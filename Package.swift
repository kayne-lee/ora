// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "Tokamak",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .library(
            name: "TokamakCore",
            targets: ["TokamakCore"]
        ),
        .executable(
            name: "Tokamak",
            targets: ["Tokamak"]
        )
    ],
    targets: [
        .target(
            name: "TokamakCore",
            path: "Sources/TokamakCore"
        ),
        .executableTarget(
            name: "Tokamak",
            dependencies: ["TokamakCore"],
            path: "Sources/Tokamak",
            resources: [
                .process("Resources")
            ]
        ),
        .testTarget(
            name: "TokamakTests",
            dependencies: ["TokamakCore"],
            path: "Tests/TokamakTests",
            resources: [
                .copy("Fixtures")
            ]
        )
    ]
)
