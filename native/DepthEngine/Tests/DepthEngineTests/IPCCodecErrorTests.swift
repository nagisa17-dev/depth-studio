// IPC 디코더 오류 경로 테스트 — 크기 상한 초과 거부, 잘린 스트림의 경계 판정
import DepthEngineTestSupport
import Foundation
import IPCProtocol

final class IPCCodecErrorTests: XCTestCase {
    func testOversizeHeaderRejectedBeforeAllocation() {
        let decoder = IPCFrameDecoder()
        let oversizeLength: UInt32 = 2 * 1024 * 1024 // 1 MiB 캡을 초과하는 2 MiB
        var lengthBigEndian = oversizeLength.bigEndian
        var chunk = Data(bytes: &lengthBigEndian, count: 4)
        chunk.append(Data(repeating: 0, count: 16)) // 전체 2MiB가 아니라 일부만 전달 — 할당 이전에 거부되어야 함

        XCTAssertThrowsError(try decoder.feed(chunk)) { error in
            guard case IPCCodecError.headerTooLarge(let size) = error else {
                XCTFail("headerTooLarge가 아닌 오류: \(error)")
                return
            }
            XCTAssertEqual(size, Int(oversizeLength))
        }
    }

    func testTruncatedStreamIsNotAtBoundary() throws {
        let header = try JSONEncoder().encode(
            StartCommand(jobId: "job-trunc", inputPath: "/tmp/a.mp4", outputPath: "/tmp/b.mp4", settings: JobSettings())
        )
        let payload = Data(repeating: 0xAB, count: 64)
        let fullFrame = IPCFrameEncoder.encode(header: header, payload: payload)

        // 프레임 중간(대략 절반)에서 스트림을 잘라 partial EOF를 시뮬레이션한다.
        let truncated = Data(fullFrame.prefix(fullFrame.count / 2))

        let decoder = IPCFrameDecoder()
        let frames = try decoder.feed(truncated)

        XCTAssertTrue(frames.isEmpty, "잘린 스트림에서는 완전한 프레임이 나오면 안 됨")
        XCTAssertFalse(decoder.assertAtBoundary(), "잘린 스트림은 프레임 경계가 아니어야 함")
    }
}
