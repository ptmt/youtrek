// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "YouTrek",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "YouTrek", targets: ["YouTrek"])
    ],
    dependencies: [
        .package(url: "https://github.com/openid/AppAuth-iOS.git", from: "1.7.5"),
        .package(url: "https://github.com/stephencelis/SQLite.swift", from: "0.15.0")
    ],
    targets: [
        .executableTarget(
            name: "YouTrek",
            dependencies: [
                .product(name: "AppAuth", package: "AppAuth-iOS"),
                .product(name: "SQLite", package: "SQLite.swift")
            ],
            exclude: ["Assets.xcassets"]
        ),
        .testTarget(name: "YouTrekTests", dependencies: ["YouTrek"])
    ]
)
