// A5(HDR REJECT 정책) + A7(decode-zero 가드) 통합 테스트 — 둘 다 정상적인 fixture-gen 경로로는 만들 수
// 없는 특수 파일이 필요해, 이 파일에서 AVAssetWriter를 직접 다뤄 최소 재현 fixture를 만든다.
import AVFoundation
import CoreMedia
import CoreVideo
import DepthEngineTestSupport
import DepthPipeline
import Foundation
import IPCProtocol
import MediaIO

final class PipelineGuardTests: XCTestCase {
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    private static let modelURL = repoRoot.appendingPathComponent("resources/models/DepthAnythingV2SmallF16.mlmodelc")

    private func tempURL(_ name: String) -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("depth-studio-guard-\(name)-\(UUID().uuidString).mp4")
    }

    // MARK: - A5: HDR(PQ) 태그 입력은 명시 거부(REJECT) — 모델 로드 전에 조기 실패해야 한다.

    /// PQ 전달함수(transfer function) 색공간 태그가 붙은 1프레임 mp4를 직접 만든다(AssetProber.isHDR은
    /// 순수 메타데이터 기반 판정이라, 실제 HDR 콘텐츠/10bit가 아니어도 태그만으로 재현 가능하다 — brew
    /// ffmpeg나 실 HDR 클립 없이도 이 정책을 검증할 수 있는 유일한 현실적 방법).
    private func writeHDRTaggedFixture(to url: URL) throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let colorProperties: [String: Any] = [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_SMPTE_ST_2084_PQ,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020
        ]
        let outputSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 64,
            AVVideoHeightKey: 64,
            AVVideoColorPropertiesKey: colorProperties
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: outputSettings)
        input.expectsMediaDataInRealTime = false
        let pixelBufferAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64,
            kCVPixelBufferHeightKey as String: 64
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: pixelBufferAttributes)
        guard writer.canAdd(input) else { throw TestAssertionFailure("input 추가 실패") }
        writer.add(input)
        guard writer.startWriting() else { throw TestAssertionFailure("startWriting 실패: \(writer.error?.localizedDescription ?? "?")") }
        writer.startSession(atSourceTime: .zero)

        var pixelBufferOut: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pixelBufferOut)
        _ = adaptor.append(pixelBufferOut!, withPresentationTime: .zero)
        writer.endSession(atSourceTime: CMTime(value: 1, timescale: 30))

        let sema = DispatchSemaphore(value: 0)
        writer.finishWriting { sema.signal() }
        sema.wait()
        guard writer.status == .completed else {
            throw TestAssertionFailure("finishWriting 실패: \(writer.error?.localizedDescription ?? "status=\(writer.status.rawValue)")")
        }
    }

    func testHDRTaggedInputIsDetectedByProber() async throws {
        let url = tempURL("hdr-detect")
        defer { try? FileManager.default.removeItem(at: url) }
        try writeHDRTaggedFixture(to: url)

        let result = try await AssetProber().probe(url: url)
        XCTAssertTrue(result.isHDR, "PQ 태그 입력은 probe에서 isHDR=true로 검출되어야 함")
        XCTAssertEqual(result.transferFunction, "SMPTE_ST_2084_PQ")
    }

    func testHDRInputRejectedByPipelineRunnerBeforeModelLoad() async throws {
        guard FileManager.default.fileExists(atPath: Self.modelURL.path) else {
            XCTFail("모델이 없음 — scripts/build-native.sh로 먼저 준비하세요.")
            return
        }
        let inputURL = tempURL("hdr-reject-in")
        defer { try? FileManager.default.removeItem(at: inputURL) }
        try writeHDRTaggedFixture(to: inputURL)

        let outputURL = tempURL("hdr-reject-out")
        defer { try? FileManager.default.removeItem(at: outputURL) }

        let options = RunOptions(inputURL: inputURL, outputURL: outputURL, modelURL: Self.modelURL, computeUnits: .all)
        do {
            _ = try await PipelineRunner().run(options: options)
            XCTFail("HDR 입력은 반드시 실패해야 함")
        } catch let error as EngineError {
            XCTAssertEqual(error.code, EngineErrorCode.hdrUnsupported)
        } catch {
            XCTFail("EngineError가 아닌 오류: \(error)")
        }
        // 조기 거부 확인 — 출력 파일도, partial 파일도 남지 않아야 한다(모델 로드 전에 실패했으므로 인코더도 생성되지 않음).
        XCTAssertFalse(FileManager.default.fileExists(atPath: outputURL.path))
    }

    // MARK: - A7: decode-zero 가드 — 코드 존재는 PipelineRunner.swift에서 확인 가능(리뷰 참고).
    //
    // 커버리지 한계(정직하게 기록): "probe는 duration>0로 통과하지만 실제 비디오 샘플은 0개"인 파일을
    // AVAssetWriter로 직접 재현을 시도했다 — writer.add(input) 후 append를 한 번도 호출하지 않고
    // endSession(atSourceTime: 2초)만으로 finishWriting까지 성공시켜도(status==.completed), 그렇게 만든
    // 파일은 AVURLAsset이 아예 열지 못한다(실측: `AVFoundationErrorDomain -11829 "Cannot Open" —
    // "This media may be damaged", AVErrorFailedDependenciesKey=(Duration)`) — 즉 AVAssetWriter가
    // finishWriting에 "성공"으로 보고해도, 샘플이 하나도 없는 비디오 트랙을 가진 mp4는 사실상 유효한
    // 컨테이너가 아니라서 probe() 자체가 `noVideoTrack`보다도 이전 단계(asset 로드)에서 막힌다. 즉
    // "probe는 성공하지만 decode가 0프레임"인 시나리오는 이 환경에서 사용 가능한 도구(AVAssetWriter,
    // ffmpeg 없음)로는 유효한 파일로 재현할 수 없었다 — A9(unsupported_codec)와 동일한 종류의 한계다.
    // 코드 리뷰로 정확성은 확인했다: PipelineRunner.run()은 소스 디코드 루프에서 `sourceFrameCount`를
    // 세고, `sampler.finish()`/`encoder.finish()` 호출 전에 `sourceFrameCount > 0`을 가드해 실패 시
    // `.decodeFailed`를 던진다(native/DepthEngine/Sources/DepthPipeline/PipelineRunner.swift).
}
