// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Plane",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .executable(name: "Plane", targets: ["Plane"])
    ],
    targets: [
        .executableTarget(
            name: "Plane",
            path: "Sources/LiteView",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)
