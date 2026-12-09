// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MetrotokenCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "MetrotokenCore", targets: ["MetrotokenCore"]),
        .executable(name: "metrotoken-probe", targets: ["MetrotokenProbe"]),
    ],
    targets: [
        .target(name: "MetrotokenCore"),
        // Dev tool: fetch a provider from the terminal and print the snapshot / response shape.
        .executableTarget(name: "MetrotokenProbe", dependencies: ["MetrotokenCore"]),
        .testTarget(
            name: "MetrotokenCoreTests",
            dependencies: ["MetrotokenCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
