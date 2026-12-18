// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Isle",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(name: "Isle", path: "Sources/Isle")
    ],
    swiftLanguageModes: [.v5]
)
