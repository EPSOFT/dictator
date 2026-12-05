// swift-tools-version:5.5

import PackageDescription

let deps: [(String, String)] = [
    ("DocumentXPC", "../../../../packages/DocumentXPC"),
    ("TelegramContext", "../../../../packages/TelegramContext"),
    ("AgentAccessibility", "../AgentAccessibility"),
    ("LockdownMode", "../../../../packages/LockdownMode"),
    ("TelegramLinks", "../../../../packages/TelegramLinks"),
]

let package = Package(
    name: "LocalAgent",
    platforms: [.macOS(.v10_13)],
    products: [
        .library(name: "LocalAgent", targets: ["LocalAgent"]),
    ],
    dependencies: [
        .package(name: "SharedCore", path: "../../../../packages/SharedCore"),
        .package(name: "HiddenChats", path: "../../../../packages/HiddenChats"),
        .package(name: "ImageDecodeXPC", path: "../../../../packages/ImageDecodeXPC"),
        .package(name: "Loom", path: "../../../../packages/Loom"),
    ] + deps.map { .package(name: $0.0, path: $0.1) },
    targets: [
        .target(
            name: "LocalAgent",
            dependencies: [
                .product(name: "SharedCore", package: "SharedCore"),
                .product(name: "HiddenChats", package: "HiddenChats"),
                .product(name: "LoomAssetWire", package: "Loom"),
            ] + deps.map { .product(name: $0.0, package: $0.0, condition: nil) },
            path: "Sources/LocalAgent",
            exclude: ["Resources/telegram-tools.json"],
            resources: [.copy("Resources/harness-marker.txt")]),
        .testTarget(
            name: "LocalAgentTests",
            dependencies: [
                "LocalAgent",
                .product(name: "SharedCore", package: "SharedCore"),
                .product(name: "TelegramContext", package: "TelegramContext"),
                .product(name: "ImageDecodeServer", package: "ImageDecodeXPC"),
            ],
            path: "Tests/LocalAgentTests"),
    ]
)
