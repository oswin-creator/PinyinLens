// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PinyinLensUI",
    platforms: [.macOS("15.0")],
    products: [
        .library(name: "PinyinLensUI", targets: ["PinyinLensUI"])
    ],
    dependencies: [
        .package(path: "../PinyinLensCore"),
        .package(path: "../PinyinLensPlugins"),
    ],
    targets: [
        .target(
            name: "PinyinLensUI",
            dependencies: [
                .product(name: "PinyinLensCore", package: "PinyinLensCore"),
                .product(name: "PinyinLensPlugins", package: "PinyinLensPlugins"),
            ]
        ),
        .testTarget(
            name: "PinyinLensUITests",
            dependencies: ["PinyinLensUI"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
