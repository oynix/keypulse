// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Keypulse",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(
            name: "KeypulseCore",
            targets: ["KeypulseCore"]
        ),
        .executable(
            name: "Keypulse",
            targets: ["KeypulseApp"]
        )
    ],
    targets: [
        .target(
            name: "KeypulseCore",
            path: "Sources/KeypulseCore"
        ),
        .executableTarget(
            name: "KeypulseApp",
            dependencies: ["KeypulseCore"],
            path: "Sources/KeypulseApp"
        ),
        .testTarget(
            name: "KeypulseCoreTests",
            dependencies: ["KeypulseCore"],
            path: "Tests/KeypulseCoreTests"
        )
    ]
)
