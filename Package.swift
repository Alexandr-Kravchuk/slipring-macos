// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "slipring-macos",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "slipring", targets: ["slipring"])],
    targets: [
        .target(name: "SlipringKit"),
        .executableTarget(name: "slipring", dependencies: ["SlipringKit"]),
        .testTarget(name: "SlipringKitTests", dependencies: ["SlipringKit"]),
    ],
    // Threads here share state behind explicit locks, and pixel buffers are not Sendable.
    swiftLanguageModes: [.v5]
)
