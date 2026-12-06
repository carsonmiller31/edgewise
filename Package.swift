// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "Edgewise",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "EdgewiseCore"),
        .executableTarget(name: "Edgewise", dependencies: ["EdgewiseCore"]),
        .testTarget(name: "EdgewiseCoreTests", dependencies: ["EdgewiseCore"]),
    ],
    swiftLanguageModes: [.v5]
)
