// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PinyinLensPlugins",
    platforms: [.macOS("15.0")],
    products: [
        .library(name: "PinyinLensPlugins", targets: ["PinyinLensPlugins"]),
        .executable(name: "pinyinlens-plugin-probe", targets: ["PinyinLensPluginProbe"]),
    ],
    dependencies: [
        .package(path: "../PinyinLensCore"),
        .package(path: "../PinyinLensDictionary"),
    ],
    targets: [
        .target(
            name: "PinyinLensPlugins",
            dependencies: [
                .product(name: "PinyinLensCore", package: "PinyinLensCore"),
                .product(
                    name: "PinyinLensDictionary",
                    package: "PinyinLensDictionary"
                ),
            ],
            linkerSettings: [
                .linkedLibrary("z")
            ]
        ),
        .executableTarget(
            name: "PinyinLensPluginProbe",
            dependencies: ["PinyinLensPlugins"]
        ),
        .testTarget(
            name: "PinyinLensPluginsTests",
            dependencies: ["PinyinLensPlugins"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
