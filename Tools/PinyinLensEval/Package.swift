// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PinyinLensEval",
    platforms: [.macOS("15.0")],
    products: [
        .library(
            name: "PinyinLensEvalSupport",
            targets: ["PinyinLensEvalSupport"]
        ),
        .executable(
            name: "AppleTranslationCompare",
            targets: ["AppleTranslationCompare"]
        ),
    ],
    dependencies: [
        .package(path: "../../Packages/PinyinLensCore"),
        .package(path: "../../Packages/PinyinLensDictionary"),
        .package(path: "../../Packages/PinyinLensInference"),
        .package(path: "../../Packages/PinyinLensMac"),
    ],
    targets: [
        .target(
            name: "PinyinLensEvalSupport"
        ),
        .executableTarget(
            name: "PinyinLensEval",
            dependencies: [
                .product(name: "PinyinLensCore", package: "PinyinLensCore"),
                .product(name: "PinyinLensDictionary", package: "PinyinLensDictionary"),
                .product(name: "PinyinLensInference", package: "PinyinLensInference"),
            ]
        ),
        .executableTarget(
            name: "DictionaryChoices",
            dependencies: [
                .product(name: "PinyinLensCore", package: "PinyinLensCore"),
                .product(name: "PinyinLensDictionary", package: "PinyinLensDictionary"),
            ]
        ),
        .executableTarget(
            name: "TranslationCompare",
            dependencies: [
                .product(name: "PinyinLensCore", package: "PinyinLensCore"),
                .product(name: "PinyinLensInference", package: "PinyinLensInference"),
            ]
        ),
        .executableTarget(
            name: "TranslationModeCompare",
            dependencies: [
                .product(name: "PinyinLensCore", package: "PinyinLensCore"),
                .product(name: "PinyinLensDictionary", package: "PinyinLensDictionary"),
                .product(name: "PinyinLensInference", package: "PinyinLensInference"),
            ]
        ),
        .executableTarget(
            name: "ContextAXProbe"
        ),
        .executableTarget(
            name: "CandidateAXProbe"
        ),
        .executableTarget(
            name: "FocusGeometryProbe",
            dependencies: [
                .product(name: "PinyinLensMac", package: "PinyinLensMac")
            ]
        ),
        .executableTarget(
            name: "WeTypeAXProbe"
        ),
        .executableTarget(
            name: "CandidateProfileProbe",
            dependencies: [
                .product(name: "PinyinLensMac", package: "PinyinLensMac")
            ]
        ),
        .executableTarget(
            name: "SelectedTextItemCacheProbe",
            dependencies: [
                .product(name: "PinyinLensMac", package: "PinyinLensMac")
            ]
        ),
        .executableTarget(
            name: "SelectedChildGroupCandidateProbe",
            dependencies: [
                .product(name: "PinyinLensMac", package: "PinyinLensMac")
            ]
        ),
        .executableTarget(
            name: "AppleTranslationCompare",
            dependencies: [
                "PinyinLensEvalSupport",
                .product(name: "PinyinLensCore", package: "PinyinLensCore"),
                .product(name: "PinyinLensInference", package: "PinyinLensInference"),
            ]
        ),
        .testTarget(
            name: "PinyinLensEvalSupportTests",
            dependencies: ["PinyinLensEvalSupport"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
