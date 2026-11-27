// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "macdown",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "macdown", targets: ["macdown"])
    ],
    targets: [
        .executableTarget(
            name: "macdown",
            path: "Sources/macdown"
        ),
        .testTarget(
            name: "macdownTests",
            dependencies: ["macdown"],
            path: "Tests/macdownTests"
        )
    ]
)
