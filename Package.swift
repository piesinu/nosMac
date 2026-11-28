// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NosMac",
    platforms: [.macOS("26.4")],
    targets: [
        .executableTarget(
            name: "NosMac",
            path: "Sources/NosMac",
            exclude: ["Resources"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
