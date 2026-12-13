// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PinyinLensBenchmark",
    platforms: [.macOS("15.0")],
    products: [
        .executable(name: "PinyinLensBenchmark", targets: ["PinyinLensBenchmark"])
    ],
    dependencies: [
        .package(path: "../PinyinLensCore"),
        .package(path: "../PinyinLensDictionary"),
    ],
    targets: [
        .executableTarget(
            name: "PinyinLensBenchmark",
            dependencies: [
                .product(name: "PinyinLensCore", package: "PinyinLensCore"),
                .product(name: "PinyinLensDictionary", package: "PinyinLensDictionary"),
            ]
        )
    ],
    swiftLanguageModes: [.v6]
)
