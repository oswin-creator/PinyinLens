// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PinyinLensDictionary",
    platforms: [.macOS("15.0")],
    products: [
        .library(name: "PinyinLensDictionary", targets: ["PinyinLensDictionary"]),
        .executable(
            name: "pinyinlens-dictionary-builder",
            targets: ["PinyinLensDictionaryBuilder"]
        ),
    ],
    dependencies: [
        .package(path: "../PinyinLensCore")
    ],
    targets: [
        .target(
            name: "PinyinLensDictionary",
            dependencies: [.product(name: "PinyinLensCore", package: "PinyinLensCore")],
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedLibrary("z"),
            ]
        ),
        .executableTarget(
            name: "PinyinLensDictionaryBuilder",
            dependencies: ["PinyinLensDictionary"]
        ),
        .testTarget(
            name: "PinyinLensDictionaryTests",
            dependencies: ["PinyinLensDictionary", "PinyinLensCore"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
