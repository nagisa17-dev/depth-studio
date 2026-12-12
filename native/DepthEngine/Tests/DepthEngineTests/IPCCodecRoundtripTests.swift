// IPC 코덱 왕복 테스트 — 전 메시지 타입을 한 청크로 인코딩·디코딩해 동일성 검증
import DepthEngineTestSupport
import Foundation
import IPCProtocol

final class IPCCodecRoundtripTests: XCTestCase {
    func testRoundtripAllMessageTypesInOneChunk() throws {
        let encoder = JSONEncoder()

        struct Case {
            let name: String
            let header: Data
            let payload: Data
        }

        // preview 프레임에만 100KB 바이너리 페이로드를 실어 대용량 페이로드 경로도 함께 검증한다.
        let previewPayload = Data((0..<100_000).map { UInt8(truncatingIfNeeded: $0) })

        let cases: [Case] = [
            Case(name: "probe", header: try encoder.encode(ProbeCommand(inputPath: "/tmp/in.mp4")), payload: Data()),
            Case(
                name: "start",
                header: try encoder.encode(StartCommand(
                    jobId: "job-1",
                    inputPath: "/tmp/in.mp4",
                    outputPath: "/tmp/out.mp4",
                    settings: JobSettings()
                )),
                payload: Data()
            ),
            Case(name: "cancel", header: try encoder.encode(CancelCommand(jobId: "job-1")), payload: Data()),
            Case(name: "shutdown", header: try encoder.encode(ShutdownCommand()), payload: Data()),
            Case(name: "ping", header: try encoder.encode(PingCommand()), payload: Data()),
            Case(name: "ready", header: try encoder.encode(ReadyEvent()), payload: Data()),
            Case(
                name: "metadata",
                header: try encoder.encode(MetadataEvent(
                    jobId: "job-1",
                    durationSeconds: 12.5,
                    width: 1920,
                    height: 1080,
                    rotationDegrees: 0,
                    sourceFps: 29.97,
                    codec: "h264"
                )),
                payload: Data()
            ),
            Case(
                name: "progress",
                header: try encoder.encode(ProgressEvent(
                    jobId: "job-1",
                    phase: "inference",
                    completed: 10,
                    total: 100,
                    uniqueCompleted: 8,
                    outputCompleted: 10,
                    inferenceFps: 37.4,
                    outputFps: 30,
                    etaSeconds: 12.1
                )),
                payload: Data()
            ),
            Case(name: "preview", header: try encoder.encode(PreviewEvent(jobId: "job-1")), payload: previewPayload),
            Case(
                name: "warning",
                header: try encoder.encode(WarningEvent(jobId: "job-1", code: "slow-io", message: "느린 디스크 감지")),
                payload: Data()
            ),
            Case(name: "log", header: try encoder.encode(LogEvent(level: "info", message: "엔진 시작")), payload: Data()),
            Case(
                name: "complete",
                header: try encoder.encode(CompleteEvent(
                    jobId: "job-1",
                    outputPath: "/tmp/out.mp4",
                    uniqueFramesInferred: 90,
                    outputFrames: 100,
                    elapsedSeconds: 30.2
                )),
                payload: Data()
            ),
            Case(name: "cancelled", header: try encoder.encode(CancelledEvent(jobId: "job-1")), payload: Data()),
            Case(
                name: "error",
                header: try encoder.encode(ErrorEvent(
                    jobId: "job-1",
                    code: "decode-failed",
                    message: "디코딩 실패",
                    recovery: "다른 파일을 선택하세요"
                )),
                payload: Data()
            ),
            Case(name: "pong", header: try encoder.encode(PongEvent()), payload: Data())
        ]

        var stream = Data()
        for testCase in cases {
            stream.append(IPCFrameEncoder.encode(header: testCase.header, payload: testCase.payload))
        }

        let decoder = IPCFrameDecoder()
        let frames = try decoder.feed(stream)

        XCTAssertEqual(frames.count, cases.count)
        for (frame, expected) in zip(frames, cases) {
            XCTAssertEqual(frame.header, expected.header, "\(expected.name) 헤더 불일치")
            XCTAssertEqual(frame.payload, expected.payload, "\(expected.name) 페이로드 불일치")
        }
        XCTAssertTrue(decoder.assertAtBoundary(), "모든 프레임 소비 후 경계에 있어야 함")
    }
}
