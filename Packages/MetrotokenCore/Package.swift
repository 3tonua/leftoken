// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MetrotokenCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "MetrotokenCore", targets: ["MetrotokenCore"]),
    ],
    targets: [
        .target(name: "MetrotokenCore"),
        .testTarget(name: "MetrotokenCoreTests", dependencies: ["MetrotokenCore"]),
    ]
)
