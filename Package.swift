// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "SpaceViewer",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "SpaceViewerCore", targets: ["SpaceViewerCore"]),
        .executable(name: "SpaceViewerApp", targets: ["SpaceViewerApp"])
    ],
    targets: [
        .target(
            name: "SpaceViewerCore",
            path: "Sources/SpaceViewerCore"
        ),
        .executableTarget(
            name: "SpaceViewerApp",
            dependencies: ["SpaceViewerCore"],
            path: "Sources/SpaceViewerApp"
        ),
        .executableTarget(
            name: "SpaceViewerTests",
            dependencies: ["SpaceViewerCore"],
            path: "Tests/SpaceViewerTests"
        )
    ]
)
