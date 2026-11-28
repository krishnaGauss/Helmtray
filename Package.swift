// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Helmtray",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Helmtray", targets: ["Helmtray"])
    ],
    targets: [
        .executableTarget(
            name: "Helmtray",
            path: "Sources/Helmtray"
        ),
        .testTarget(
            name: "HelmtrayTests",
            dependencies: ["Helmtray"],
            path: "Tests/HelmtrayTests"
        )
    ],
    swiftLanguageModes: [.v6]
)
