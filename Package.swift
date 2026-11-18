// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Arbor",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "Arbor", targets: ["Arbor"]),
        .library(name: "ArborCore", targets: ["ArborCore"]),
    ],
    targets: [
        .target(name: "ArborCore"),
        .executableTarget(
            name: "Arbor",
            dependencies: ["ArborCore"]
        ),
        .testTarget(
            name: "ArborCoreTests",
            dependencies: ["ArborCore"]
        ),
    ]
)
