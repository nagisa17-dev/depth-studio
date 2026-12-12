// 파이프라인 통합 테스트 — 실 모델 + 실 픽스처로 PipelineRunner 전체 경로를 검증한다
// (cfr24/cfr30/cfr60/vfr/portrait, 5초 픽스처 ≈ 150프레임)
import AVFoundation
import CoreMedia
import CoreVideo
import DepthEngineTestSupport
import DepthPipeline
import Foundation
import MediaIO
import ModelRuntime

private enum EngineTestSetupError: Error {
    case missingFixture
    case missingModel
}

final class PipelineIntegrationTests: XCTestCase {
    // Tests/DepthEngineTests/PipelineIntegrationTests.swift → ../../../../.. 로 리포지토리 루트.
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // DepthEngineTests/
        .deletingLastPathComponent() // Tests/
        .deletingLastPathComponent() // DepthEngine/
        .deletingLastPathComponent() // native/
        .deletingLastPathComponent() // depth-studio/ (리포지토리 루트)

    private static let fixturesDir = repoRoot.appendingPathComponent("fixtures")
    private static let modelURL = repoRoot
        .appendingPathComponent("resources/models/DepthAnythingV2SmallF16.mlmodelc")

    private func tempOutputURL(_ name: String) -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("depth-studio-pipeline-\(name)-\(UUID().uuidString).mp4")
    }

    private func runFixture(_ fixtureName: String) async throws -> (report: BenchmarkReport, outputURL: URL) {
        let inputURL = Self.fixturesDir.appendingPathComponent("\(fixtureName).mp4")
        guard FileManager.default.fileExists(atPath: inputURL.path) else {
            XCTFail("픽스처가 없음: \(inputURL.path) — fixture-gen으로 먼저 생성하세요.")
            throw EngineTestSetupError.missingFixture
        }
        guard FileManager.default.fileExists(atPath: Self.modelURL.path) else {
            XCTFail("모델이 없음: \(Self.modelURL.path) — scripts/build-native.sh로 먼저 준비하세요.")
            throw EngineTestSetupError.missingModel
        }
        let outputURL = tempOutputURL(fixtureName)
        let options = RunOptions(inputURL: inputURL, outputURL: outputURL, modelURL: Self.modelURL, computeUnits: .all)
        let report = try await PipelineRunner().run(options: options)
        return (report, outputURL)
    }

    /// CFR30 출력 계약(모노토닉/CFR/기대 프레임수)을 검증하고 실제 frameCount를 반환한다.
    @discardableResult
    private func assertCFR30Output(_ url: URL, expectedDurationSeconds: Double = 5.0) async throws -> Int {
        let validationReport = try await OutputValidator().validateCFR(url: url, expectedFps: 30)
        XCTAssertTrue(validationReport.monotonicAfterSort, "\(url.lastPathComponent): PTS가 정렬 후 단조 증가해야 함")
        XCTAssertTrue(validationReport.isCFR, "\(url.lastPathComponent): 30fps CFR이어야 함")
        XCTAssertTrue(validationReport.expectedFrameCountOK, "\(url.lastPathComponent): 기대 프레임수 근접해야 함")
        let expectedFrameCount = Int((expectedDurationSeconds * 30).rounded())
        XCTAssertLessThanOrEqual(
            abs(validationReport.frameCount - expectedFrameCount), 1,
            "\(url.lastPathComponent): frameCount=\(validationReport.frameCount), 기대=\(expectedFrameCount)±1"
        )
        return validationReport.frameCount
    }

    /// 중간 출력 프레임을 BGRA로 디코드해 min/max luma 차이가 20을 넘는지 확인한다(완전 균일 프레임 방지).
    /// CGImage의 불투명 바이트 레이아웃에 의존하지 않도록 outputSettings로 BGRA를 명시 요청해 채널을
    /// 직접 안다(B=G=R, grayscale이므로 B채널만 스캔).
    private func assertMiddleFrameNotUniform(_ url: URL, frameCount: Int) async throws {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first, "출력 파일에 비디오 트랙이 없음")

        let outputSettings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        let readerOutput = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
        let reader = try AVAssetReader(asset: asset)
        guard reader.canAdd(readerOutput) else {
            XCTFail("리더에 출력을 추가할 수 없음")
            return
        }
        reader.add(readerOutput)
        guard reader.startReading() else {
            XCTFail("리더 시작 실패: \(reader.error?.localizedDescription ?? "알 수 없는 오류")")
            return
        }

        let targetIndex = frameCount / 2
        var index = 0
        var targetPixelBuffer: CVPixelBuffer?
        while let sampleBuffer = readerOutput.copyNextSampleBuffer() {
            // 빈 마커 샘플버퍼 혼입 방지 (L-005).
            guard CMSampleBufferGetNumSamples(sampleBuffer) > 0 else { continue }
            if index == targetIndex {
                targetPixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer)
                break
            }
            index += 1
        }

        let pixelBuffer = try XCTUnwrap(targetPixelBuffer, "중간 프레임(index \(targetIndex))을 읽지 못함")

        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(pixelBuffer), "픽셀 데이터 베이스 주소를 얻지 못함")

        var minGray: UInt8 = 255
        var maxGray: UInt8 = 0
        for y in 0..<height {
            let row = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt8.self)
            for x in 0..<width {
                let gray = row[x * 4] // BGRA의 B채널 — grayscale이므로 B=G=R.
                minGray = min(minGray, gray)
                maxGray = max(maxGray, gray)
            }
        }
        XCTAssertTrue(
            Int(maxGray) - Int(minGray) > 20,
            "\(url.lastPathComponent) 중간 프레임이 균일함(min=\(minGray), max=\(maxGray)) — 콘텐츠 이상 의심"
        )
    }

    func testCFR24Fixture() async throws {
        let (_, outputURL) = try await runFixture("cfr24")
        defer { try? FileManager.default.removeItem(at: outputURL) }
        let frameCount = try await assertCFR30Output(outputURL)
        try await assertMiddleFrameNotUniform(outputURL, frameCount: frameCount)
    }

    func testCFR30Fixture() async throws {
        let (_, outputURL) = try await runFixture("cfr30")
        defer { try? FileManager.default.removeItem(at: outputURL) }
        let frameCount = try await assertCFR30Output(outputURL)
        try await assertMiddleFrameNotUniform(outputURL, frameCount: frameCount)
    }

    func testCFR60Fixture() async throws {
        let (_, outputURL) = try await runFixture("cfr60")
        defer { try? FileManager.default.removeItem(at: outputURL) }
        let frameCount = try await assertCFR30Output(outputURL)
        try await assertMiddleFrameNotUniform(outputURL, frameCount: frameCount)
    }

    func testVFRFixture() async throws {
        let (_, outputURL) = try await runFixture("vfr")
        defer { try? FileManager.default.removeItem(at: outputURL) }
        let frameCount = try await assertCFR30Output(outputURL)
        try await assertMiddleFrameNotUniform(outputURL, frameCount: frameCount)
    }

    /// portrait: 출력 치수가 세로로 회전되어 있어야 한다(원본 640×360이 회전 적용 후 360×640).
    func testPortraitFixtureIsRotatedAndValid() async throws {
        let (_, outputURL) = try await runFixture("portrait")
        defer { try? FileManager.default.removeItem(at: outputURL) }
        let frameCount = try await assertCFR30Output(outputURL)

        let asset = AVURLAsset(url: outputURL)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let naturalSize = try await track.load(.naturalSize)
        XCTAssertTrue(
            naturalSize.height > naturalSize.width,
            "portrait 출력은 세로가 더 길어야 함(실측 \(naturalSize.width)x\(naturalSize.height))"
        )

        try await assertMiddleFrameNotUniform(outputURL, frameCount: frameCount)
    }
}
