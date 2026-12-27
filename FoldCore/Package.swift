// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "FoldCore",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "FoldCore", targets: ["FoldCore"]),
    ],
    targets: [
        .target(name: "FoldCore"),
        .testTarget(name: "FoldCoreTests", dependencies: ["FoldCore"]),
    ],
    swiftLanguageModes: [.v6]
)
