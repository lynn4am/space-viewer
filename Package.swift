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
        .target(
            name: "SpaceViewerAppCore",
            dependencies: ["SpaceViewerCore"],
            path: "Sources/SpaceViewerApp"
        ),
        .executableTarget(
            name: "SpaceViewerApp",
            dependencies: ["SpaceViewerAppCore"],
            path: "Sources/SpaceViewerAppMain"
        ),
        .executableTarget(
            name: "SpaceViewerTests",
            dependencies: ["SpaceViewerCore", "SpaceViewerAppCore"],
            path: "Tests/SpaceViewerTests"
        )
    ]
)
