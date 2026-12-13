// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PinyinLensMac",
    platforms: [.macOS("15.0")],
    products: [
        .library(name: "PinyinLensMac", targets: ["PinyinLensMac"])
    ],
    dependencies: [
        .package(path: "../PinyinLensCore"),
        .package(path: "../PinyinLensRimeRelayCore"),
    ],
    targets: [
        .target(
            name: "PinyinLensMac",
            dependencies: [
                .product(name: "PinyinLensCore", package: "PinyinLensCore"),
                .product(
                    name: "PinyinLensRimeRelayCore",
                    package: "PinyinLensRimeRelayCore"
                ),
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Carbon"),
                .linkedFramework("Translation"),
            ]
        ),
        .testTarget(
            name: "PinyinLensMacTests",
            dependencies: [
                "PinyinLensMac",
                .product(
                    name: "PinyinLensRimeRelayCore",
                    package: "PinyinLensRimeRelayCore"
                ),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
