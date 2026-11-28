// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "M916Control",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "M916Control", targets: ["M916App"])],
    targets: [
        .target(name: "M916Core"),
        .executableTarget(name: "M916App", dependencies: ["M916Core"]),
        .testTarget(name: "M916CoreTests", dependencies: ["M916Core"]),
        .testTarget(name: "M916AppTests", dependencies: ["M916App"])
    ]
)
