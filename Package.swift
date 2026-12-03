// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BarNest",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "BarNest", targets: ["BarNest"])],
    targets: [
        .executableTarget(name: "BarNest", swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "BarNestTests", dependencies: ["BarNest"])
    ]
)
