// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "Ora",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .library(
            name: "OraCore",
            targets: ["OraCore"]
        ),
        .executable(
            name: "Ora",
            targets: ["Ora"]
        )
    ],
    targets: [
        .target(
            name: "OraCore",
            path: "Sources/OraCore"
        ),
        .executableTarget(
            name: "Ora",
            dependencies: ["OraCore"],
            path: "Sources/Ora",
            resources: [
                .process("Resources")
            ]
        ),
        .testTarget(
            name: "OraTests",
            dependencies: ["OraCore"],
            path: "Tests/OraTests",
            resources: [
                .copy("Fixtures")
            ]
        )
    ]
)
