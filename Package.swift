// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Corduroy",
    platforms: [.macOS(.v15), .iOS(.v18), .watchOS(.v11)],
    products: [.library(name: "SkiCore", targets: ["SkiCore"])],
    targets: [
        .target(name: "SkiCore"),
        .executableTarget(name: "skiday", dependencies: ["SkiCore"]),
        .testTarget(name: "SkiCoreTests", dependencies: ["SkiCore"], exclude: ["Samples"]),
    ],
    swiftLanguageModes: [.v5]
)
