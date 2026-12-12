// C3 — scene-cut 감지 단위 테스트(L1 거리 순수 함수) + 통합 테스트(scenecut.mp4 vs cfr30.mp4 리셋 카운트)
//
// 튜닝 경위(실측): 초기 fixtures/scenecut.mp4는 MediaIO/FixtureRenderer의 그라디언트 값을 bucket마다
// wraparound(&+)로 미는 방식이었다. (x+y+frameIndex)가 이미 0..255를 고르게 순환하므로 wraparound
// 오프셋은 값의 "위치"만 relabel할 뿐 히스토그램 모양은 거의 그대로 보존한다 — 실측 결과 cut 경계
// L1거리(0.066)가 비-cut 구간 노이즈(0.06)와 거의 구분되지 않았다(threshold를 어떻게 잡아도 분리 불가).
// FixtureRenderer를 bucket별 clamp(포화) 밝기 bias로 바꿔 fixtures/scenecut.mp4를 재생성한 뒤 재측정:
// cut 경계 L1거리 [1.371, 1.051](5초 클립의 실제 컷 2회, t=2s/4s) vs 비-cut 노이즈 상한 0.055 —
// SceneCutDetector.threshold=0.8이 그 사이 한가운데(양쪽 모두 넉넉한 마진)에 정확히 위치함을 확인했다.
import AVFoundation
import CoreMedia
import DepthEngineTestSupport
import DepthPipeline
import Foundation
import MediaIO
import PostProcessing

final class SceneCutTests: XCTestCase {
    // MARK: - 단위: L1 거리 순수 함수

    func testL1DistanceZeroForIdenticalHistograms() throws {
        let h: [Float] = [0.1, 0.2, 0.3, 0.4]
        XCTAssertEqual(SceneCutDetector.l1Distance(h, h), 0, accuracy: 0.0001)
    }

    /// 정규화 히스토그램(합=1)이 완전히 겹치지 않으면(disjoint) L1 거리는 최댓값 2.0.
    func testL1DistanceMaxForDisjointHistograms() throws {
        let a: [Float] = [1.0, 0.0, 0.0, 0.0]
        let b: [Float] = [0.0, 0.0, 0.0, 1.0]
        XCTAssertEqual(SceneCutDetector.l1Distance(a, b), 2.0, accuracy: 0.0001)
    }

    func testL1DistanceIsSymmetric() throws {
        let a: [Float] = [0.5, 0.1, 0.3, 0.1]
        let b: [Float] = [0.1, 0.4, 0.2, 0.3]
        XCTAssertEqual(SceneCutDetector.l1Distance(a, b), SceneCutDetector.l1Distance(b, a), accuracy: 0.0001)
    }

    /// evaluate()는 첫 프레임(비교 대상 없음)에서는 항상 false를 반환해야 한다.
    func testSceneCutDetectorFirstFrameNeverTriggersReset() throws {
        let detector = SceneCutDetector()
        let attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary]
        var pixelBufferOut: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, 8, 8, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pixelBufferOut)
        let buffer = pixelBufferOut!
        XCTAssertFalse(detector.evaluate(modelInputBGRA: buffer))
        XCTAssertEqual(detector.resetCount, 0)
    }

    // MARK: - 통합: 실제 fixture + 전체 파이프라인

    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    private static let fixturesDir = repoRoot.appendingPathComponent("fixtures")
    private static let modelURL = repoRoot.appendingPathComponent("resources/models/DepthAnythingV2SmallF16.mlmodelc")

    private func tempOutputURL(_ name: String) -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("depth-studio-scenecut-\(name)-\(UUID().uuidString).mp4")
    }

    /// fixtures/scenecut.mp4(5초, 2초 간격 하드컷 → 컷 2회: t=2s, t=4s)를 전체 파이프라인으로 처리하면
    /// sceneCutResetCount가 정확히 2여야 한다.
    func testScenecutFixtureTriggersExactlyAtHardCuts() async throws {
        let inputURL = Self.fixturesDir.appendingPathComponent("scenecut.mp4")
        guard FileManager.default.fileExists(atPath: inputURL.path), FileManager.default.fileExists(atPath: Self.modelURL.path) else {
            XCTFail("픽스처 또는 모델이 없음 — fixture-gen/scripts/build-native.sh로 먼저 준비하세요.")
            return
        }
        let outputURL = tempOutputURL("scenecut")
        defer { try? FileManager.default.removeItem(at: outputURL) }
        let options = RunOptions(inputURL: inputURL, outputURL: outputURL, modelURL: Self.modelURL, computeUnits: .all)
        let report = try await PipelineRunner().run(options: options)
        XCTAssertEqual(report.sceneCutResetCount, 2, "5초 scenecut.mp4(2초 간격 하드컷)는 정확히 2회 리셋되어야 함")
    }

    /// fixtures/cfr30.mp4(그라디언트 모션, 하드컷 없음)는 scene-cut이 전혀 트리거되면 안 된다(오탐 없음).
    func testGradientMotionFixtureNeverTriggersFalsePositive() async throws {
        let inputURL = Self.fixturesDir.appendingPathComponent("cfr30.mp4")
        guard FileManager.default.fileExists(atPath: inputURL.path), FileManager.default.fileExists(atPath: Self.modelURL.path) else {
            XCTFail("픽스처 또는 모델이 없음")
            return
        }
        let outputURL = tempOutputURL("cfr30")
        defer { try? FileManager.default.removeItem(at: outputURL) }
        let options = RunOptions(inputURL: inputURL, outputURL: outputURL, modelURL: Self.modelURL, computeUnits: .all)
        let report = try await PipelineRunner().run(options: options)
        XCTAssertEqual(report.sceneCutResetCount, 0, "cfr30.mp4(그라디언트 모션)는 scene-cut 오탐이 없어야 함")
    }
}
