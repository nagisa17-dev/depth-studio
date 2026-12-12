// F5(버전 강제)/F10(설정값 검증 — fps/smoothing 포함) IPC 레벨 테스트. 실제 DepthEngineCLI를 subprocess로
// 구동한다 — CLISubprocessTests.swift의 IPCTestClient/siblingExecutableURL 등 공유 헬퍼를 재사용한다
// (같은 DepthEngineTests 타깃 안이라 internal 가시성으로 파일 간에 접근 가능).
import DepthEngineTestSupport
import Foundation
import IPCProtocol

final class IPCValidationTests: XCTestCase {
    private func tempOutputURL(_ name: String) -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("depth-studio-validation-\(name)-\(UUID().uuidString).mp4")
    }

    private func makeClient() throws -> IPCTestClient? {
        let cliURL = siblingExecutableURL("DepthEngineCLI")
        guard FileManager.default.fileExists(atPath: cliURL.path) else { return nil }
        return try IPCTestClient(cliURL: cliURL)
    }

    private func expectReadyEvent(_ client: IPCTestClient) throws {
        let frame = try XCTUnwrap(client.waitForFrame(timeoutSeconds: 10), "ready 이벤트가 도착하지 않음")
        let type = try TypeField.peekType(headerData: frame.header)
        XCTAssertEqual(type, "ready")
    }

    /// F10: fps는 항상 30이어야 한다 — 60은 즉시 invalid_settings로 거부돼야 한다(job 점유 전).
    func testStartWithFps60IsRejectedAsInvalidSettings() throws {
        guard let client = try makeClient() else {
            XCTFail("DepthEngineCLI 실행 파일이 없음")
            return
        }
        defer { client.terminateIfRunning() }
        try expectReadyEvent(client)

        var settings = JobSettings()
        settings.fps = 60
        let jobId = UUID().uuidString
        try client.send(StartCommand(
            jobId: jobId, inputPath: "/tmp/depth-studio-nonexistent-input.mp4",
            outputPath: tempOutputURL("fps60").path, settings: settings
        ))

        let frame = try XCTUnwrap(client.waitForFrame(ofType: "error", maxFrames: 5, timeoutSeconds: 10), "오류 이벤트가 도착하지 않음")
        let type = try TypeField.peekType(headerData: frame.header)
        XCTAssertEqual(type, "error")
        let errorEvent = try JSONDecoder().decode(ErrorEvent.self, from: frame.header)
        XCTAssertEqual(errorEvent.code, "invalid_settings", "fps=60은 invalid_settings로 거부돼야 함(실측 \(errorEvent.code))")

        try client.send(ShutdownCommand())
        _ = waitWithTimeout(client.process, timeoutSeconds: 5)
    }

    /// F10: smoothing은 유한하고 0.0~0.95 범위여야 한다. 표준 JSONEncoder는 비유한 Double(NaN/Infinity)
    /// 인코딩을 기본적으로 거부하므로(Codable 경로로는 재현 불가), JSON 숫자 문법상 유효하지만 파싱 시
    /// Double 표현범위를 넘어 +Infinity로 오버플로하는 리터럴("1e400")을 raw 헤더 바이트에 직접 심어
    /// "와이어로 실제 도달 가능한 비유한 값"을 재현한다. 서버가 이를 성공적으로 non-finite Double로
    /// 디코딩해 invalid_settings로 거부하는지, 또는 디코드 단계에서 malformed_frame으로 거부하는지는
    /// Foundation JSON 파서 구현 세부사항이라 둘 다 "구조화 오류로 거부됨"이라는 불변식은 동일하게 검증한다.
    func testStartWithNonFiniteSmoothingIsRejectedWithStructuredError() throws {
        guard let client = try makeClient() else {
            XCTFail("DepthEngineCLI 실행 파일이 없음")
            return
        }
        defer { client.terminateIfRunning() }
        try expectReadyEvent(client)

        let jobId = UUID().uuidString
        let outputPath = tempOutputURL("nonfinite-smoothing").path
        let rawHeader = """
        {"version":1,"type":"start","jobId":"\(jobId)","inputPath":"/tmp/depth-studio-nonexistent-input.mp4","outputPath":"\(outputPath)","settings":{"fps":30,"maxSide":768,"style":"gray","invert":false,"smoothing":1e400,"previewFps":5,"computeUnits":"all"}}
        """
        client.sendRaw(IPCFrameEncoder.encode(header: Data(rawHeader.utf8), payload: Data()))

        let frame = try XCTUnwrap(client.waitForFrame(ofType: "error", maxFrames: 5, timeoutSeconds: 10), "오류 이벤트가 도착하지 않음")
        let type = try TypeField.peekType(headerData: frame.header)
        XCTAssertEqual(type, "error", "비유한 smoothing은 어떤 형태로든 구조화 오류로 거부돼야 함")
        let errorEvent = try JSONDecoder().decode(ErrorEvent.self, from: frame.header)
        XCTAssertTrue(
            errorEvent.code == "invalid_settings" || errorEvent.code == "malformed_frame",
            "실측 코드: \(errorEvent.code) — invalid_settings(디코드 성공 후 isFinite 가드) 또는 " +
                "malformed_frame(디코드 단계 자체 거부) 둘 중 하나여야 함"
        )

        try client.send(ShutdownCommand())
        _ = waitWithTimeout(client.process, timeoutSeconds: 5)
    }

    /// F5: 프로토콜 버전은 1만 지원한다 — 다른 값은 unsupported_version 오류.
    func testPingWithUnsupportedVersionIsRejected() throws {
        guard let client = try makeClient() else {
            XCTFail("DepthEngineCLI 실행 파일이 없음")
            return
        }
        defer { client.terminateIfRunning() }
        try expectReadyEvent(client)

        var command = PingCommand()
        command.version = 2
        try client.send(command)

        let frame = try XCTUnwrap(client.waitForFrame(ofType: "error", maxFrames: 3, timeoutSeconds: 10), "오류 이벤트가 도착하지 않음")
        let type = try TypeField.peekType(headerData: frame.header)
        XCTAssertEqual(type, "error")
        let errorEvent = try JSONDecoder().decode(ErrorEvent.self, from: frame.header)
        XCTAssertEqual(errorEvent.code, "unsupported_version", "실측 코드: \(errorEvent.code)")

        try client.send(ShutdownCommand())
        _ = waitWithTimeout(client.process, timeoutSeconds: 5)
    }

    /// F5: 활성 job과 jobId가 다른 cancel은 오류가 아니라 경고로 취급되고 무시돼야 한다.
    func testCancelWithUnknownJobIdProducesWarningNotError() throws {
        guard let client = try makeClient() else {
            XCTFail("DepthEngineCLI 실행 파일이 없음")
            return
        }
        defer { client.terminateIfRunning() }
        try expectReadyEvent(client)

        try client.send(CancelCommand(jobId: "no-such-job-id"))

        let frame = try XCTUnwrap(client.waitForFrame(timeoutSeconds: 10), "이벤트가 도착하지 않음")
        let type = try TypeField.peekType(headerData: frame.header)
        XCTAssertEqual(type, "warning", "존재하지 않는 jobId의 cancel은 warning이어야 함(실측 \(type))")
        let warningEvent = try JSONDecoder().decode(WarningEvent.self, from: frame.header)
        XCTAssertEqual(warningEvent.code, "no_such_job")

        try client.send(ShutdownCommand())
        _ = waitWithTimeout(client.process, timeoutSeconds: 5)
    }
}
