// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "SkydiveLocal",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "skydivelocal", targets: ["skydivelocal"]),
        .executable(name: "skydivelocal-bench", targets: ["skydivelocal-bench"]),
        .library(name: "SkydiveLocalCore", targets: ["SkydiveLocalCore"]),
    ],
    targets: [
        .target(name: "SkydiveLocalCore"),
        .executableTarget(name: "skydivelocal", dependencies: ["SkydiveLocalCore"]),
        .executableTarget(name: "skydivelocal-bench", dependencies: ["SkydiveLocalCore"]),
        .testTarget(name: "SkydiveLocalCoreTests", dependencies: ["SkydiveLocalCore"]),
    ]
)
