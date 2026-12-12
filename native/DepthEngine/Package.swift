// swift-tools-version: 6.0
// DepthEngine SwiftPM 패키지 — Depth Anything V2 Core ML 처리 엔진
import PackageDescription

let package = Package(
    name: "DepthEngine",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "IPCProtocol", targets: ["IPCProtocol"]),
        .library(name: "MediaIO", targets: ["MediaIO"]),
        .library(name: "ModelRuntime", targets: ["ModelRuntime"]),
        .library(name: "PostProcessing", targets: ["PostProcessing"]),
        .library(name: "DepthPipeline", targets: ["DepthPipeline"]),
        .executable(name: "DepthEngineCLI", targets: ["DepthEngineCLI"]),
        .executable(name: "fixture-gen", targets: ["FixtureGen"]),
        .executable(name: "output-verify", targets: ["OutputVerify"]),
        // NOTE: 이 머신(CLT-only)엔 XCTest.framework/Testing 모듈이 없어 표준 .testTarget이 동작하지 않는다
        // (LESSONS_LEARNED L-004). DepthEngineTests는 자체 러너를 가진 일반 executable로 대체했다.
        .executable(name: "DepthEngineTests", targets: ["DepthEngineTests"])
    ],
    targets: [
        .target(
            name: "IPCProtocol",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "MediaIO",
            dependencies: ["IPCProtocol"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "ModelRuntime",
            dependencies: ["IPCProtocol"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "PostProcessing",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "DepthPipeline",
            dependencies: ["IPCProtocol", "MediaIO", "ModelRuntime", "PostProcessing"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "DepthEngineCLI",
            dependencies: ["DepthPipeline", "MediaIO", "ModelRuntime", "IPCProtocol", "PostProcessing"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "FixtureGen",
            dependencies: ["MediaIO"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "OutputVerify",
            dependencies: ["MediaIO"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "DepthEngineTestSupport",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // .testTarget이 아니라 .executableTarget이다 — 이유는 위 products의 NOTE와 L-004 참고.
        // 디렉토리는 원래 요청대로 Tests/DepthEngineTests를 그대로 사용한다.
        .executableTarget(
            name: "DepthEngineTests",
            dependencies: [
                "IPCProtocol", "MediaIO", "ModelRuntime", "PostProcessing", "DepthPipeline", "DepthEngineTestSupport"
            ],
            path: "Tests/DepthEngineTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
