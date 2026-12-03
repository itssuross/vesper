// swift-tools-version: 6.4

import PackageDescription

let package = Package(
    name: "vesper",
    platforms: [
        .macOS(.v26),
    ],
    products: [
        .executable(name: "vesper", targets: ["VesperCLI"]),
    ],
    targets: [
        .target(
            name: "VesperCore",
            dependencies: []
        ),
        .target(
            name: "VesperTerminal",
            dependencies: []
        ),
        .target(
            name: "VesperFS",
            dependencies: ["VesperCore"]
        ),
        .target(
            name: "VesperPreview",
            dependencies: ["VesperCore", "VesperFS"]
        ),
        .target(
            name: "VesperUI",
            dependencies: ["VesperCore", "VesperTerminal"]
        ),
        .executableTarget(
            name: "VesperCLI",
            dependencies: [
                "VesperCore",
                "VesperTerminal",
                "VesperFS",
                "VesperPreview",
                "VesperUI",
            ]
        ),
        .testTarget(
            name: "VesperCoreTests",
            dependencies: ["VesperCore"]
        ),
        .testTarget(
            name: "VesperTerminalTests",
            dependencies: ["VesperTerminal"]
        ),
        .testTarget(
            name: "VesperFSTests",
            dependencies: ["VesperFS"]
        ),
        .testTarget(
            name: "VesperPreviewTests",
            dependencies: ["VesperPreview"]
        ),
        .testTarget(
            name: "VesperUITests",
            dependencies: ["VesperUI"]
        ),
        .testTarget(
            name: "VesperCLITests",
            dependencies: [
                "VesperCLI",
                "VesperCore",
                "VesperTerminal",
                "VesperPreview",
                "VesperUI",
            ]
        ),
    ]
)

for target in package.targets {
    target.swiftSettings = (target.swiftSettings ?? []) + [
        .treatAllWarnings(as: .error),
    ]
}
