// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "EPUBReader",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "EPUBCore", targets: ["EPUBCore"]),
        .executable(name: "EPUBReader", targets: ["EPUBReaderApp"]),
    ],
    dependencies: [
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", from: "0.9.19"),
    ],
    targets: [
        .target(
            name: "EPUBCore",
            dependencies: [.product(name: "ZIPFoundation", package: "ZIPFoundation")]
        ),
        .executableTarget(
            name: "EPUBReaderApp",
            dependencies: ["EPUBCore"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .executableTarget(
            name: "EPUBSmoke",
            dependencies: ["EPUBCore"]
        ),
        .testTarget(
            name: "EPUBCoreTests",
            dependencies: ["EPUBCore"]
        ),
    ]
)
