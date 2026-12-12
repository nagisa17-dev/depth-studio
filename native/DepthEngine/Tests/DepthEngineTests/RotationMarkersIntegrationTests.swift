// A16 — 회전/미러링/업라이트 콘텐츠 정확성 테스트. fixtures/markers{0,90,180,270}.mp4는 640×360에 4개
// 비대칭 코너 마커(TL=luma 250, TR=180, BL=120, BR=60, 배경 20)를 담고 AVAssetWriterInput.transform으로
// 각도만큼 회전 태그가 붙어 있다(MediaIO/FixtureProfiles.markers 참고).
//
// 검증 전략(두 레이어로 분리 — 근거는 실측):
// 1) **전처리(FramePreprocessor) 레이어**: preferredTransform 적용 후 모델 입력 버퍼의 코너 luma를 직접
//    확인한다. 이 단계는 순수 기하 리샘플(CIImage 변환)이라 완전히 결정적이며, 실측 결과 코너 순위가
//    원본 luma 순위(TL>TR>BL>BR)를 그대로 보존한다 — 4개 회전 전부에서 예측한 매핑과 정확히 일치함을
//    확인했다(아래 표). **회전이 실제로 코너를 옮기는지"를 증명하는 핵심 증거는 이 레이어다.**
// 2) **최종 출력(뎁스 컬러맵 후) 레이어**: 실제로 파이프라인 전체(모델 추론 포함)를 돌려 CFR30 무결성 +
//    회전에 따른 치수 스왑 + 중간 프레임 비균일성(완전히 무너지지 않았는지)을 확인한다.
//    주의: 뎁스 모델 출력의 코너별 정밀한 순위 비교는 **여기서는 검증하지 않는다** — 실측 결과, 모델이
//    "프레임 상단/하단 위치"에 대한 강한 편향을 가져(모델 자체의 학습 사전지식), 회전이 완전히 깨진
//    파이프라인도 우연히 비슷한 상단-밝음/하단-어두움 패턴을 낼 수 있음을 확인했다 — 즉 최종 뎁스값
//    순위만으로는 회전 정확성을 안정적으로 판별할 수 없다(false-positive 위험). 이런 이유로 결정적
//    기하 검증을 전처리 레이어로 옮겼다 — 실제로 파이프라인이 다루는 대상(preferredTransform 적용)은
//    동일하며 신뢰도만 높였다.
//
// 실측 회전 매핑(모델 입력 128×128, m=6 오프셋 샘플, CIImage 변환 체인 그대로):
//   0°  : TL=163 TR=122 BL=85  BR=45   (원본 순서 그대로: TL>TR>BL>BR)
//   90° : TL=122 TR=45  BL=163 BR=85   (raw TL→출력 BL, raw TR→출력 TL, raw BL→출력 BR, raw BR→출력 TR)
//   180°: TL=45  TR=85  BL=122 BR=163  (대각선 스왑: TL↔BR, TR↔BL)
//   270°: TL=85  TR=163 BL=45  BR=122  (raw TL→출력 TR, raw TR→출력 BR, raw BL→출력 TL, raw BR→출력 BL)
// 네 경우 모두 4-cycle 회전군으로 자기 일관적(90°×2=180°, 90°×3=270° 매핑과 정확히 일치)임을 확인했다.
import AVFoundation
import CoreImage
import CoreMedia
import CoreVideo
import DepthEngineTestSupport
import DepthPipeline
import Foundation
import MediaIO

private struct CornerLuma {
    let tl: UInt8
    let tr: UInt8
    let bl: UInt8
    let br: UInt8
}

final class RotationMarkersIntegrationTests: XCTestCase {
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // DepthEngineTests/
        .deletingLastPathComponent() // Tests/
        .deletingLastPathComponent() // DepthEngine/
        .deletingLastPathComponent() // native/
        .deletingLastPathComponent() // depth-studio/ (리포지토리 루트)
    private static let fixturesDir = repoRoot.appendingPathComponent("fixtures")
    private static let modelURL = repoRoot.appendingPathComponent("resources/models/DepthAnythingV2SmallF16.mlmodelc")

    /// 지정 fixture의 첫 프레임을 FramePreprocessor에 통과시켜 모델 입력 버퍼의 4개 코너 luma를 읽는다
    /// (BGRA이므로 B==G==R, gray 콘텐츠라 B채널만 읽으면 luma). 모델 크기를 쓸 필요는 없다 — 이 테스트는
    /// 전처리(기하 변환)만 검증하므로 임의의 작은 크기(128×128)로도 충분하고 더 빠르다.
    private func preprocessedCorners(fixtureName: String) async throws -> CornerLuma {
        let url = Self.fixturesDir.appendingPathComponent("\(fixtureName).mp4")
        guard FileManager.default.fileExists(atPath: url.path) else {
            XCTFail("픽스처가 없음: \(url.path) — fixture-gen markers0/90/180/270으로 먼저 생성하세요.")
            throw CocoaError(.fileNoSuchFile)
        }
        let probeResult = try await AssetProber().probe(url: url)
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let reader = try FrameReader(asset: asset, track: track)
        guard let (_, pixelBuffer) = try reader.nextFrame() else {
            XCTFail("\(fixtureName): 소스 프레임을 읽지 못함")
            throw CocoaError(.fileReadCorruptFile)
        }

        let ciContext = CIContext(options: [.useSoftwareRenderer: false])
        let preprocessor = try FramePreprocessor(modelInputWidth: 128, modelInputHeight: 128)
        let modelInput = try preprocessor.preprocess(
            sourceBuffer: pixelBuffer,
            preferredTransform: probeResult.preferredTransform.cgAffineTransform,
            displayWidth: probeResult.displayWidth,
            displayHeight: probeResult.displayHeight,
            ciContext: ciContext
        )

        CVPixelBufferLockBaseAddress(modelInput, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(modelInput, .readOnly) }
        let w = CVPixelBufferGetWidth(modelInput)
        let h = CVPixelBufferGetHeight(modelInput)
        let bpr = CVPixelBufferGetBytesPerRow(modelInput)
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(modelInput)).assumingMemoryBound(to: UInt8.self)
        func luma(_ x: Int, _ y: Int) -> UInt8 { base[y * bpr + x * 4] }
        let m = 6 // 코너에서 살짝 안쪽으로 들어간 샘플 지점(리샘플 경계 흐림 회피)
        return CornerLuma(tl: luma(m, m), tr: luma(w - 1 - m, m), bl: luma(m, h - 1 - m), br: luma(w - 1 - m, h - 1 - m))
    }

    /// **핵심 증거(결정적 기하 레이어)**: 4개 회전 전부에서 예측된 코너 대응(주석 상단 표)이 실제로
    /// 나타나는지 순위 비교로 검증한다. 절대값 대신 순위(>)를 쓰는 이유는 리샘플 보간 세부 구현이
    /// 바뀌어도(예: CIContext 옵션 변경) 깨지지 않는 강건한 불변식이기 때문이다 — 4개 코너 값이 서로
    /// ~40 단위 이상 벌어져 있어(실측) 순위는 노이즈에 흔들리지 않는다.
    func testPreprocessingCornerMappingForAllRotations() async throws {
        let c0 = try await preprocessedCorners(fixtureName: "markers0")
        XCTAssertTrue(c0.tl > c0.tr && c0.tr > c0.bl && c0.bl > c0.br, "0°: TL>TR>BL>BR이어야 함 (실측 \(c0))")

        let c90 = try await preprocessedCorners(fixtureName: "markers90")
        XCTAssertTrue(c90.bl > c90.tl && c90.tl > c90.br && c90.br > c90.tr, "90°: BL>TL>BR>TR이어야 함(원본 TL이 출력 BL로 이동) (실측 \(c90))")

        let c180 = try await preprocessedCorners(fixtureName: "markers180")
        XCTAssertTrue(c180.br > c180.bl && c180.bl > c180.tr && c180.tr > c180.tl, "180°: BR>BL>TR>TL이어야 함(대각선 스왑) (실측 \(c180))")

        let c270 = try await preprocessedCorners(fixtureName: "markers270")
        XCTAssertTrue(c270.tr > c270.br && c270.br > c270.tl && c270.tl > c270.bl, "270°: TR>BR>TL>BL이어야 함(원본 TL이 출력 TR로 이동) (실측 \(c270))")
    }

    // MARK: - 최종 출력(전체 파이프라인) 레이어 — CFR30 무결성 + 회전별 치수 스왑 + 비균일성만 확인.

    private func tempOutputURL(_ name: String) -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("depth-studio-markers-\(name)-\(UUID().uuidString).mp4")
    }

    private func runMarkersFixtureEndToEnd(_ name: String, expectSwappedDimensions: Bool) async throws {
        let inputURL = Self.fixturesDir.appendingPathComponent("\(name).mp4")
        guard FileManager.default.fileExists(atPath: inputURL.path) else {
            XCTFail("픽스처가 없음: \(inputURL.path)")
            return
        }
        guard FileManager.default.fileExists(atPath: Self.modelURL.path) else {
            XCTFail("모델이 없음: \(Self.modelURL.path) — scripts/build-native.sh로 먼저 준비하세요.")
            return
        }
        let outputURL = tempOutputURL(name)
        defer { try? FileManager.default.removeItem(at: outputURL) }

        let options = RunOptions(inputURL: inputURL, outputURL: outputURL, modelURL: Self.modelURL, computeUnits: .all)
        _ = try await PipelineRunner().run(options: options)

        let validationReport = try await OutputValidator().validateCFR(
            url: outputURL, expectedFps: 30, expectedFrameCount: Int((2.0 * 30).rounded())
        )
        XCTAssertTrue(validationReport.monotonicAfterSort, "\(name): PTS가 정렬 후 단조 증가해야 함")
        XCTAssertTrue(validationReport.isCFR, "\(name): 30fps CFR이어야 함")
        XCTAssertTrue(validationReport.expectedFrameCountOK, "\(name): 기대 프레임수 근접해야 함")
        XCTAssertTrue(validationReport.firstPTSExactZero, "\(name): 첫 PTS가 정확히 0이어야 함")

        let asset = AVURLAsset(url: outputURL)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let naturalSize = try await track.load(.naturalSize)
        if expectSwappedDimensions {
            XCTAssertTrue(naturalSize.height > naturalSize.width, "\(name): 90/270도 회전은 세로가 더 길어야 함(실측 \(naturalSize.width)x\(naturalSize.height))")
        } else {
            XCTAssertTrue(naturalSize.width > naturalSize.height, "\(name): 0/180도 회전은 가로가 더 길어야 함(실측 \(naturalSize.width)x\(naturalSize.height))")
        }

        try await assertMiddleFrameNotUniform(outputURL, frameCount: validationReport.frameCount)
    }

    /// 완전히 무너진(균일한) 출력을 방지하는 최소 sanity — PipelineIntegrationTests와 동일한 방식이지만
    /// 그 파일의 private 헬퍼를 재사용할 수 없어(Swift private는 타입 스코프) 이 파일에 맞게 다시 구현했다.
    private func assertMiddleFrameNotUniform(_ url: URL, frameCount: Int) async throws {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first, "출력 파일에 비디오 트랙이 없음")
        let outputSettings: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        let readerOutput = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
        let reader = try AVAssetReader(asset: asset)
        guard reader.canAdd(readerOutput) else { XCTFail("리더에 출력을 추가할 수 없음"); return }
        reader.add(readerOutput)
        guard reader.startReading() else { XCTFail("리더 시작 실패"); return }

        let targetIndex = frameCount / 2
        var index = 0
        var targetPixelBuffer: CVPixelBuffer?
        while let sampleBuffer = readerOutput.copyNextSampleBuffer() {
            guard CMSampleBufferGetNumSamples(sampleBuffer) > 0 else { continue }
            if index == targetIndex {
                targetPixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer)
                break
            }
            index += 1
        }
        let pixelBuffer = try XCTUnwrap(targetPixelBuffer, "중간 프레임을 읽지 못함")
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(pixelBuffer))
        var minGray: UInt8 = 255
        var maxGray: UInt8 = 0
        for y in 0..<height {
            let row = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt8.self)
            for x in 0..<width {
                let gray = row[x * 4]
                minGray = min(minGray, gray)
                maxGray = max(maxGray, gray)
            }
        }
        XCTAssertTrue(Int(maxGray) - Int(minGray) > 10, "\(url.lastPathComponent) 중간 프레임이 균일함(min=\(minGray), max=\(maxGray))")
    }

    func testMarkers0EndToEnd() async throws { try await runMarkersFixtureEndToEnd("markers0", expectSwappedDimensions: false) }
    func testMarkers90EndToEnd() async throws { try await runMarkersFixtureEndToEnd("markers90", expectSwappedDimensions: true) }
    func testMarkers180EndToEnd() async throws { try await runMarkersFixtureEndToEnd("markers180", expectSwappedDimensions: false) }
    func testMarkers270EndToEnd() async throws { try await runMarkersFixtureEndToEnd("markers270", expectSwappedDimensions: true) }
}
