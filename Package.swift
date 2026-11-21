// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LiteView",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .executable(name: "LiteView", targets: ["LiteView"])
    ],
    targets: [
        .executableTarget(
            name: "LiteView",
            path: "Sources/LiteView",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)
