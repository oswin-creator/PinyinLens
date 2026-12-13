// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PinyinLensRimeRelayCore",
    platforms: [.macOS("15.0")],
    products: [
        .library(
            name: "PinyinLensRimeRelayCore",
            targets: ["PinyinLensRimeRelayCore"]
        )
    ],
    targets: [
        .target(name: "PinyinLensRimeRelayCore"),
        .testTarget(
            name: "PinyinLensRimeRelayCoreTests",
            dependencies: ["PinyinLensRimeRelayCore"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
