// A2(writer-failure spin 방지) + A3(partial 파일명 충돌 회피) + A11(release에서도 살아있는 append 규율
// 가드) 단위/통합 테스트. 실제 모델 없이 VideoEncoder만으로 검증한다.
import AVFoundation
import CoreVideo
import DepthEngineTestSupport
import Foundation
import IPCProtocol
import MediaIO

final class VideoEncoderTests: XCTestCase {
    private func tempOutputURL(_ name: String) -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("depth-studio-encoder-\(name)-\(UUID().uuidString).mp4")
    }

    private func makeBGRABuffer(width: Int, height: Int) -> CVPixelBuffer {
        var pixelBufferOut: CVPixelBuffer?
        let attrs: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary]
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pixelBufferOut)
        return pixelBufferOut!
    }

    // MARK: - A3: partial 파일명 충돌 회피

    /// 동일 출력 경로를 노리는 두 인코더 인스턴스의 partial 경로가 서로 달라야 한다(uuid8 접미사).
    func testPartialFileNamesAreUniquePerInvocationForSameOutput() throws {
        let outputURL = tempOutputURL("collision")
        let encoder1 = try VideoEncoder(outputURL: outputURL, width: 64, height: 64, estimatedOutputBytes: 1024)
        defer { encoder1.cancelAndCleanup() }
        let encoder2 = try VideoEncoder(outputURL: outputURL, width: 64, height: 64, estimatedOutputBytes: 1024)
        defer { encoder2.cancelAndCleanup() }

        XCTAssertTrue(encoder1.partialFilePath != encoder2.partialFilePath, "동시 두 인코더의 partial 경로가 같은 출력에 대해 달라야 함")
        XCTAssertTrue(encoder1.partialFilePath.contains(".partial-"), "partial 경로는 .partial-<uuid8> 패턴을 포함해야 함(실측 \(encoder1.partialFilePath))")
        XCTAssertTrue(encoder2.partialFilePath.contains(".partial-"))
    }

    /// 다른 job이 소유할 수 있는 stale `*.partial-*.mp4` 파일은 새 인코더 초기화 시 건드리면 안 된다.
    func testStalePartialFromAnotherJobIsNotTouched() throws {
        let outputURL = tempOutputURL("stale")
        try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let staleURL = URL(fileURLWithPath: outputURL.path + ".partial-deadbeef.mp4")
        FileManager.default.createFile(atPath: staleURL.path, contents: Data("stale".utf8))
        defer { try? FileManager.default.removeItem(at: staleURL) }

        let encoder = try VideoEncoder(outputURL: outputURL, width: 64, height: 64, estimatedOutputBytes: 1024)
        defer { encoder.cancelAndCleanup() }

        XCTAssertTrue(FileManager.default.fileExists(atPath: staleURL.path), "다른 job의 stale partial 파일은 건드리지 않아야 함")
        XCTAssertTrue(encoder.partialFilePath != staleURL.path, "새 인코더는 stale 파일과 다른 고유 경로를 써야 함")
    }

    // MARK: - A2: writer-failure spin 방지(회귀 테스트 — 구 버전은 취소된 writer에 append 시 무한 대기)

    /// cancelAndCleanup() 이후 append를 시도하면 무한 대기 없이 짧은 시간 안에 EngineError(.encodeFailed)를
    /// 던져야 한다 — 이 테스트는 "writer 실패/취소 상태를 wait 루프 안에서 감지"하는 A2 수정의 회귀 테스트다
    /// (구 버전은 이 시나리오에서 `while !input.isReadyForMoreMediaData { usleep(500) }`가 영원히 돌 수 있었다).
    func testAppendAfterCancelThrowsPromptlyRatherThanHanging() throws {
        let outputURL = tempOutputURL("cancel-then-append")
        let encoder = try VideoEncoder(outputURL: outputURL, width: 64, height: 64, estimatedOutputBytes: 1024)
        let buffer = try encoder.makeOutputPixelBuffer()
        encoder.cancelAndCleanup()

        let start = DispatchTime.now()
        XCTAssertThrowsError(
            try encoder.appendUniqueFrame(buffer, presentationTime: .zero, frameIndex: 0)
        ) { error in
            guard let engineError = error as? EngineError else {
                XCTFail("EngineError가 아닌 오류: \(error)")
                return
            }
            XCTAssertEqual(engineError.code, EngineErrorCode.encodeFailed)
        }
        let elapsedSeconds = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000_000
        XCTAssertTrue(elapsedSeconds < 5.0, "취소된 writer에 append 시 즉시 실패해야 함(실측 \(elapsedSeconds)초 — A2 no-progress 타임아웃은 30초이므로 5초 초과는 회귀 신호)")
    }

    /// A2 타임아웃 상수가 문서화된 값(30초)과 일치하는지 확인(리팩터링 시 실수로 값이 바뀌는 것을 방지).
    func testAppendWaitTimeoutConstantIsThirtySeconds() throws {
        XCTAssertEqual(VideoEncoder.appendWaitTimeoutSeconds, 30.0, accuracy: 0.001)
    }

    // MARK: - A11: append 후 불변 규율 가드가 release에서도 크래시 대신 구조화 오류를 던진다

    func testAppendDuplicateWithWrongBufferThrowsInternalInvariantInsteadOfCrashing() throws {
        let outputURL = tempOutputURL("wrong-buffer")
        let encoder = try VideoEncoder(outputURL: outputURL, width: 64, height: 64, estimatedOutputBytes: 1024)
        defer { encoder.cancelAndCleanup() }

        let first = try encoder.makeOutputPixelBuffer()
        try encoder.appendUniqueFrame(first, presentationTime: CMTime(value: 0, timescale: 30), frameIndex: 0)

        // lastAppendedBuffer가 아닌 별도(새로 획득한) 버퍼로 복제 append를 시도 — 규율 위반.
        let wrongBuffer = try encoder.makeOutputPixelBuffer()
        XCTAssertThrowsError(
            try encoder.appendDuplicateFrame(wrongBuffer, presentationTime: CMTime(value: 1, timescale: 30), frameIndex: 1)
        ) { error in
            guard let engineError = error as? EngineError else {
                XCTFail("EngineError가 아닌 오류: \(error)")
                return
            }
            XCTAssertEqual(engineError.code, EngineErrorCode.internalInvariant, "잘못된 버퍼로 복제 append 시 internal_invariant여야 함(크래시 아님)")
        }
    }

    func testAppendUniqueWithSameBufferTwiceThrowsInternalInvariant() throws {
        let outputURL = tempOutputURL("reused-buffer")
        let encoder = try VideoEncoder(outputURL: outputURL, width: 64, height: 64, estimatedOutputBytes: 1024)
        defer { encoder.cancelAndCleanup() }

        let buffer = try encoder.makeOutputPixelBuffer()
        try encoder.appendUniqueFrame(buffer, presentationTime: CMTime(value: 0, timescale: 30), frameIndex: 0)

        // 같은(직전에 append된) 버퍼를 다시 "고유" 프레임으로 append하려는 시도 — 재기록 금지 위반.
        XCTAssertThrowsError(
            try encoder.appendUniqueFrame(buffer, presentationTime: CMTime(value: 1, timescale: 30), frameIndex: 1)
        ) { error in
            guard let engineError = error as? EngineError else {
                XCTFail("EngineError가 아닌 오류: \(error)")
                return
            }
            XCTAssertEqual(engineError.code, EngineErrorCode.internalInvariant)
        }
    }

    // MARK: - A12: distinctBuffersSeen 상한(64) 확인

    func testDistinctBuffersSeenCapsAtSixtyFour() throws {
        let outputURL = tempOutputURL("distinct-cap")
        let encoder = try VideoEncoder(outputURL: outputURL, width: 32, height: 32, estimatedOutputBytes: 1024)
        defer { encoder.cancelAndCleanup() }

        for i in 0..<100 {
            let buffer = try encoder.makeOutputPixelBuffer()
            if i == 0 {
                try encoder.appendUniqueFrame(buffer, presentationTime: .zero, frameIndex: 0)
            }
        }
        XCTAssertEqual(encoder.poolAcquisitionCount, 100, "poolAcquisitionCount는 상한 없이 실제 획득 횟수를 그대로 세야 함")
        XCTAssertLessThanOrEqual(encoder.distinctBuffersSeen, 64, "distinctBuffersSeen은 64개로 캡되어야 함")
    }
}
