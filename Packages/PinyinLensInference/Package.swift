// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PinyinLensInference",
    platforms: [.macOS("15.0")],
    products: [
        .library(name: "PinyinLensInference", targets: ["PinyinLensInference"]),
        .executable(name: "pinyinlens-mlx-probe", targets: ["PinyinLensMLXProbe"]),
    ],
    dependencies: [
        .package(path: "../PinyinLensCore"),
        .package(
            url: "https://github.com/ml-explore/mlx-swift-lm.git",
            exact: "3.32.3"
        ),
        .package(
            url: "https://github.com/huggingface/swift-transformers.git",
            exact: "1.3.5"
        ),
    ],
    targets: [
        .target(
            name: "PinyinLensInference",
            dependencies: [
                .product(name: "PinyinLensCore", package: "PinyinLensCore"),
                .product(name: "MLXLLM", package: "mlx-swift-lm"),
                .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
                .product(name: "Tokenizers", package: "swift-transformers"),
            ]
        ),
        .executableTarget(
            name: "PinyinLensMLXProbe",
            dependencies: [
                "PinyinLensInference",
                .product(name: "PinyinLensCore", package: "PinyinLensCore"),
            ]
        ),
        .testTarget(
            name: "PinyinLensInferenceTests",
            dependencies: ["PinyinLensInference", "PinyinLensCore"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
