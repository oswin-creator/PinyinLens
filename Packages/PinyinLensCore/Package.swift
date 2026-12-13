// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PinyinLensCore",
    platforms: [.macOS("15.0")],
    products: [
        .library(name: "PinyinLensCore", targets: ["PinyinLensCore"])
    ],
    targets: [
        .target(name: "PinyinLensCore"),
        .testTarget(
            name: "PinyinLensCoreTests",
            dependencies: ["PinyinLensCore"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
