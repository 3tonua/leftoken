// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LeftokenCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "LeftokenCore", targets: ["LeftokenCore"]),
        .executable(name: "leftoken-probe", targets: ["LeftokenProbe"]),
    ],
    targets: [
        .target(name: "LeftokenCore"),
        // Dev tool: fetch a provider from the terminal and print the snapshot / response shape.
        .executableTarget(name: "LeftokenProbe", dependencies: ["LeftokenCore"]),
        .testTarget(
            name: "LeftokenCoreTests",
            dependencies: ["LeftokenCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
