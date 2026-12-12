// A4(SIGINT/SIGTERM 취소, exit 3) + B5(IPC 서버 모드 통합) — 실제 DepthEngineCLI 실행 파일을 subprocess로
// 구동해 검증한다. 이 파일의 테스트만 실제 프로세스 spawn/신호/파이프 I/O를 다룬다.
import DepthEngineTestSupport
import Foundation
import IPCProtocol

/// 테스트가 실행 중인 DepthEngineTests 실행 파일과 같은 빌드 구성(디렉토리)에 있는 형제 실행 파일 경로를
/// 구한다 — 이렇게 하면 `swift build`(debug)로 돌린 테스트는 debug CLI를, `swift build -c release`로
/// 돌린 테스트는 release CLI를 자동으로 spawn하게 되어 두 구성 모두에서 일관되게 검증된다.
func siblingExecutableURL(_ name: String) -> URL {
    URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent(name)
}

let repoRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent() // DepthEngineTests/
    .deletingLastPathComponent() // Tests/
    .deletingLastPathComponent() // DepthEngine/
    .deletingLastPathComponent() // native/
    .deletingLastPathComponent() // depth-studio/

/// `process.waitUntilExit()`을 무기한 기다리지 않도록 상한을 둔다 — 회귀로 다시 멈추더라도 테스트
/// 스위트 전체가 무한 대기하지 않고 명확히 실패하게 한다(타임아웃 시 강제 종료 후 false 반환).
@discardableResult
func waitWithTimeout(_ process: Process, timeoutSeconds: Double) -> Bool {
    let semaphore = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in semaphore.signal() }
    if semaphore.wait(timeout: .now() + timeoutSeconds) == .timedOut {
        process.terminate() // SIGTERM
        _ = semaphore.wait(timeout: .now() + 2)
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
        }
        return false
    }
    return true
}

/// `DepthEngineCLI ipc` subprocess와 length-prefixed 프레임을 주고받는 테스트 전용 클라이언트.
/// stdout은 별도 백그라운드 스레드에서 블로킹으로 연속 드레인하며 IPCFrameDecoder로 누적 파싱한다
/// (Process/Pipe는 누군가 계속 읽어주지 않으면 자식이 write()에서 블록한다 — CLISubprocessTests의
/// SIGINT 테스트에서 실측한 것과 동일한 함정을 여기서도 피해야 한다).
final class IPCTestClient {
    let process: Process
    private let stdinHandle: FileHandle
    private let decoder = IPCFrameDecoder()
    private let condition = NSCondition()
    private var pendingFrames: [IPCFrame] = []
    private var decodeError: Error?

    init(cliURL: URL, extraArgs: [String] = []) throws {
        process = Process()
        process.executableURL = cliURL
        process.arguments = ["ipc"] + extraArgs
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = FileHandle.nullDevice
        stdinHandle = stdinPipe.fileHandleForWriting
        try process.run()

        let readHandle = stdoutPipe.fileHandleForReading
        let decoder = self.decoder
        let condition = self.condition
        Thread {
            while true {
                let data = readHandle.availableData
                if data.isEmpty { break } // EOF — 프로세스 종료.
                condition.lock()
                do {
                    let frames = try decoder.feed(data)
                    self.pendingFrames.append(contentsOf: frames)
                } catch {
                    self.decodeError = error
                }
                condition.signal()
                condition.unlock()
            }
        }.start()
    }

    func send<T: Encodable>(_ command: T, payload: Data = Data()) throws {
        let header = try JSONEncoder().encode(command)
        stdinHandle.write(IPCFrameEncoder.encode(header: header, payload: payload))
    }

    /// 인코더를 거치지 않고 원시 바이트를 그대로 stdin에 쓴다(손상 프레임 시뮬레이션용).
    func sendRaw(_ data: Data) {
        stdinHandle.write(data)
    }

    func closeStdin() {
        try? stdinHandle.close()
    }

    /// 다음 프레임을 기다린다. timeout 안에 오지 않으면 nil.
    func waitForFrame(timeoutSeconds: Double) -> IPCFrame? {
        condition.lock()
        defer { condition.unlock() }
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while pendingFrames.isEmpty {
            guard condition.wait(until: deadline) else { return nil }
        }
        return pendingFrames.removeFirst()
    }

    /// type이 일치하는 다음 프레임을 찾을 때까지 최대 maxFrames개까지 소비한다(progress처럼 여러 번 오는
    /// 이벤트 사이에서 특정 타입을 기다릴 때 사용). 도중 "error" 타입을 만나면 즉시 그 프레임을 반환한다.
    func waitForFrame(ofType targetType: String, maxFrames: Int, timeoutSeconds: Double) -> IPCFrame? {
        for _ in 0..<maxFrames {
            guard let frame = waitForFrame(timeoutSeconds: timeoutSeconds) else { return nil }
            guard let type = try? TypeField.peekType(headerData: frame.header) else { continue }
            if type == targetType || type == "error" { return frame }
        }
        return nil
    }

    func terminateIfRunning() {
        if process.isRunning {
            process.terminate()
            _ = waitWithTimeout(process, timeoutSeconds: 3)
        }
    }
}

final class CLISubprocessTests: XCTestCase {
    private func tempOutputURL(_ name: String) -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("depth-studio-cli-\(name)-\(UUID().uuidString).mp4")
    }

    /// A4: 60초 fixture를 `run`으로 처리 중 ~2초 후 SIGINT — exit code 3, partial/최종 출력 모두 미잔존.
    func testSIGINTDuringRunProducesExitThreeAndNoLeftoverFiles() throws {
        let cliURL = siblingExecutableURL("DepthEngineCLI")
        guard FileManager.default.fileExists(atPath: cliURL.path) else {
            XCTFail("DepthEngineCLI 실행 파일이 없음: \(cliURL.path)")
            return
        }
        let inputURL = repoRoot.appendingPathComponent("fixtures/cfr30_60s.mp4")
        guard FileManager.default.fileExists(atPath: inputURL.path) else {
            XCTFail("60초 fixture가 없음: \(inputURL.path)")
            return
        }
        let outputURL = tempOutputURL("sigint")
        defer {
            try? FileManager.default.removeItem(at: outputURL)
            let dir = outputURL.deletingLastPathComponent()
            if let leftovers = try? FileManager.default.contentsOfDirectory(atPath: dir.path) {
                for name in leftovers where name.hasPrefix(outputURL.lastPathComponent) {
                    try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
                }
            }
        }

        let process = Process()
        process.executableURL = cliURL
        process.arguments = ["run", "--input", inputURL.path, "--output", outputURL.path, "--compute-units", "all"]
        // 진행 로그(500ms 주기)를 아무도 안 읽는 Pipe로 보내면 OS 파이프 버퍼(64KB)가 차서 자식 프로세스가
        // write()에서 영원히 블록한다(고전적인 Process/Pipe 데드락 — 실측으로 재현/확인). 이 테스트는
        // stdout/stderr 내용에 관심이 없으므로 /dev/null로 버려 블록 자체를 없앤다.
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()

        Thread.sleep(forTimeInterval: 2.0) // 처리 진입(모델 로드+워밍업+수 프레임)까지 기다린 뒤 취소.
        process.interrupt() // SIGINT

        let exitedInTime = waitWithTimeout(process, timeoutSeconds: 25.0)
        XCTAssertTrue(exitedInTime, "SIGINT 후 25초 안에 종료되어야 함(타임아웃 시 강제 종료됨 — writer-failure spin류 회귀 신호)")
        XCTAssertEqual(process.terminationStatus, 3, "SIGINT 취소는 exit code 3이어야 함(실측 \(process.terminationStatus))")

        XCTAssertFalse(FileManager.default.fileExists(atPath: outputURL.path), "취소 후 최종 출력 파일이 남으면 안 됨")
        let dir = outputURL.deletingLastPathComponent()
        let leftoverPartials = (try? FileManager.default.contentsOfDirectory(atPath: dir.path))?
            .filter { $0.hasPrefix(outputURL.lastPathComponent) && $0.contains(".partial-") } ?? []
        XCTAssertTrue(leftoverPartials.isEmpty, "취소 후 partial-*.mp4가 남으면 안 됨(실측 \(leftoverPartials))")
    }

    // MARK: - B5: IPC 서버 모드

    private func expectReadyEvent(_ client: IPCTestClient) throws {
        let frame = try XCTUnwrap(client.waitForFrame(timeoutSeconds: 10), "ready 이벤트가 도착하지 않음")
        let type = try TypeField.peekType(headerData: frame.header)
        XCTAssertEqual(type, "ready", "첫 이벤트는 ready여야 함(실측 \(type))")
    }

    /// probe → start(짧은 fixture) → progress 관측 → complete.
    func testIPCProbeStartProgressComplete() throws {
        let cliURL = siblingExecutableURL("DepthEngineCLI")
        guard FileManager.default.fileExists(atPath: cliURL.path) else {
            XCTFail("DepthEngineCLI 실행 파일이 없음: \(cliURL.path)")
            return
        }
        let inputURL = repoRoot.appendingPathComponent("fixtures/cfr30.mp4")
        guard FileManager.default.fileExists(atPath: inputURL.path) else {
            XCTFail("cfr30.mp4 fixture가 없음")
            return
        }
        let outputURL = tempOutputURL("ipc-complete")
        defer {
            try? FileManager.default.removeItem(at: outputURL)
        }

        let client = try IPCTestClient(cliURL: cliURL)
        defer { client.terminateIfRunning() }
        try expectReadyEvent(client)

        // 1) probe
        try client.send(ProbeCommand(inputPath: inputURL.path))
        let metadataFrame = try XCTUnwrap(client.waitForFrame(timeoutSeconds: 10), "metadata 이벤트가 도착하지 않음")
        let metadataType = try TypeField.peekType(headerData: metadataFrame.header)
        XCTAssertEqual(metadataType, "metadata")

        // 2) start
        let jobId = UUID().uuidString
        try client.send(StartCommand(jobId: jobId, inputPath: inputURL.path, outputPath: outputURL.path, settings: JobSettings()))

        // 3) progress가 최소 1회 관측되는지, 그 뒤 complete가 오는지 확인(최대 500프레임까지 소비 — 5초
        // 150프레임 fixture이므로 충분히 여유 있는 상한).
        var sawProgress = false
        var completeFrame: IPCFrame?
        for _ in 0..<500 {
            guard let frame = client.waitForFrame(timeoutSeconds: 20) else { break }
            let type = try? TypeField.peekType(headerData: frame.header)
            if type == "progress" { sawProgress = true }
            if type == "complete" { completeFrame = frame; break }
            if type == "error" {
                let text = String(data: frame.header, encoding: .utf8) ?? "?"
                XCTFail("예상치 못한 error 이벤트: \(text)")
                break
            }
        }
        XCTAssertTrue(sawProgress, "처리 중 progress 이벤트가 최소 1회는 관측되어야 함")
        XCTAssertNotNil(completeFrame, "complete 이벤트가 도착해야 함")
        XCTAssertTrue(FileManager.default.fileExists(atPath: outputURL.path), "complete 이벤트 후 출력 파일이 존재해야 함")

        try client.send(ShutdownCommand())
        _ = waitWithTimeout(client.process, timeoutSeconds: 5)
        XCTAssertEqual(client.process.terminationStatus, 0, "shutdown은 exit 0이어야 함")
    }

    /// start → (mid-run) cancel → cancelled 이벤트 + partial 미잔존.
    func testIPCStartThenCancelMidRunProducesCancelledEventAndNoPartial() throws {
        let cliURL = siblingExecutableURL("DepthEngineCLI")
        guard FileManager.default.fileExists(atPath: cliURL.path) else {
            XCTFail("DepthEngineCLI 실행 파일이 없음")
            return
        }
        let inputURL = repoRoot.appendingPathComponent("fixtures/cfr30_60s.mp4")
        guard FileManager.default.fileExists(atPath: inputURL.path) else {
            XCTFail("60초 fixture가 없음")
            return
        }
        let outputURL = tempOutputURL("ipc-cancel")
        defer {
            try? FileManager.default.removeItem(at: outputURL)
            let dir = outputURL.deletingLastPathComponent()
            if let leftovers = try? FileManager.default.contentsOfDirectory(atPath: dir.path) {
                for name in leftovers where name.hasPrefix(outputURL.lastPathComponent) {
                    try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
                }
            }
        }

        let client = try IPCTestClient(cliURL: cliURL)
        defer { client.terminateIfRunning() }
        try expectReadyEvent(client)

        let jobId = UUID().uuidString
        try client.send(StartCommand(jobId: jobId, inputPath: inputURL.path, outputPath: outputURL.path, settings: JobSettings()))

        // 최소 한 번의 progress를 확인해 확실히 처리 중임을 보장한 뒤 취소한다.
        let progressFrame = client.waitForFrame(ofType: "progress", maxFrames: 20, timeoutSeconds: 15)
        XCTAssertNotNil(progressFrame, "취소 전 최소 1회 progress가 있어야 함(처리가 실제로 시작됐는지 확인)")

        try client.send(CancelCommand(jobId: jobId))

        var sawCancelled = false
        for _ in 0..<50 {
            guard let frame = client.waitForFrame(timeoutSeconds: 15) else { break }
            let type = try? TypeField.peekType(headerData: frame.header)
            if type == "cancelled" { sawCancelled = true; break }
            if type == "complete" {
                XCTFail("취소가 요청됐는데 complete가 먼저 도착함(경합 가능성 — 취소가 너무 늦게 전달됨)")
                break
            }
        }
        XCTAssertTrue(sawCancelled, "cancel 요청 후 cancelled 이벤트가 도착해야 함")

        XCTAssertFalse(FileManager.default.fileExists(atPath: outputURL.path), "취소 후 최종 출력이 남으면 안 됨")
        let dir = outputURL.deletingLastPathComponent()
        let leftoverPartials = (try? FileManager.default.contentsOfDirectory(atPath: dir.path))?
            .filter { $0.hasPrefix(outputURL.lastPathComponent) && $0.contains(".partial-") } ?? []
        XCTAssertTrue(leftoverPartials.isEmpty, "취소 후 partial-*.mp4가 남으면 안 됨(실측 \(leftoverPartials))")

        try client.send(ShutdownCommand())
        _ = waitWithTimeout(client.process, timeoutSeconds: 5)
    }

    /// F7: finalize 커밋 지점 이후 도착한 cancel은 무시되고(경고만) job이 정상 complete로 끝나야 한다.
    /// "finalizing" phase progress 이벤트를 실제로 관측한 "뒤"에 cancel을 보낸다 — PipelineRunner가
    /// encoder.finish() 안에서만 이 phase를 보고하고, markCommitted()는 그 전에 이미 호출돼 있으므로
    /// (코드 순서 보장), 이 이벤트를 봤다는 사실 자체가 "이미 커밋 지점을 지났다"의 결정적 증거다 —
    /// 그래서 타이밍 경합(sleep으로 대충 맞추기)이 아니라 이벤트 순서로 결정적으로 재현 가능하다.
    func testIPCCancelAfterFinalizeCommitIsIgnoredWithWarningAndJobCompletes() throws {
        let cliURL = siblingExecutableURL("DepthEngineCLI")
        guard FileManager.default.fileExists(atPath: cliURL.path) else {
            XCTFail("DepthEngineCLI 실행 파일이 없음")
            return
        }
        let inputURL = repoRoot.appendingPathComponent("fixtures/cfr30.mp4")
        guard FileManager.default.fileExists(atPath: inputURL.path) else {
            XCTFail("cfr30.mp4 fixture가 없음")
            return
        }
        let outputURL = tempOutputURL("ipc-cancel-after-commit")
        defer {
            try? FileManager.default.removeItem(at: outputURL)
        }

        let client = try IPCTestClient(cliURL: cliURL)
        defer { client.terminateIfRunning() }
        try expectReadyEvent(client)

        let jobId = UUID().uuidString
        try client.send(StartCommand(jobId: jobId, inputPath: inputURL.path, outputPath: outputURL.path, settings: JobSettings()))

        var sawFinalizing = false
        for _ in 0..<300 {
            guard let frame = client.waitForFrame(timeoutSeconds: 20) else { break }
            guard let type = try? TypeField.peekType(headerData: frame.header) else { continue }
            if type == "progress", let progress = try? JSONDecoder().decode(ProgressEvent.self, from: frame.header),
                progress.phase == "finalizing" {
                sawFinalizing = true
                break
            }
            if type == "complete" {
                XCTFail("finalizing phase를 보기 전에 complete가 먼저 도착함(타이밍 관측 실패)")
                break
            }
            if type == "error" {
                let text = String(data: frame.header, encoding: .utf8) ?? "?"
                XCTFail("예상치 못한 error 이벤트: \(text)")
                break
            }
        }
        XCTAssertTrue(sawFinalizing, "finalizing phase progress 이벤트를 관측하지 못함 — F7 phase 보고가 깨졌을 수 있음")

        try client.send(CancelCommand(jobId: jobId))

        var sawCommitWarning = false
        var sawComplete = false
        for _ in 0..<50 {
            guard let frame = client.waitForFrame(timeoutSeconds: 15) else { break }
            guard let type = try? TypeField.peekType(headerData: frame.header) else { continue }
            if type == "warning", let warning = try? JSONDecoder().decode(WarningEvent.self, from: frame.header),
                warning.code == "cancel_after_commit" {
                sawCommitWarning = true
            }
            if type == "complete" {
                sawComplete = true
                break
            }
            if type == "cancelled" {
                XCTFail("커밋 이후 cancel인데 cancelled 이벤트가 옴 — F7 커밋 지점 정책이 깨짐")
                break
            }
        }
        XCTAssertTrue(sawCommitWarning, "cancel_after_commit 경고 이벤트가 와야 함")
        XCTAssertTrue(sawComplete, "커밋 이후 cancel은 무시되고 job이 정상 완료돼야 함")
        XCTAssertTrue(FileManager.default.fileExists(atPath: outputURL.path), "정상 완료됐으면 출력 파일이 있어야 함")

        try client.send(ShutdownCommand())
        _ = waitWithTimeout(client.process, timeoutSeconds: 5)
    }

    func testIPCPingPong() throws {
        let cliURL = siblingExecutableURL("DepthEngineCLI")
        guard FileManager.default.fileExists(atPath: cliURL.path) else {
            XCTFail("DepthEngineCLI 실행 파일이 없음")
            return
        }
        let client = try IPCTestClient(cliURL: cliURL)
        defer { client.terminateIfRunning() }
        try expectReadyEvent(client)

        try client.send(PingCommand())
        let frame = try XCTUnwrap(client.waitForFrame(timeoutSeconds: 10), "pong이 도착하지 않음")
        let pongType = try TypeField.peekType(headerData: frame.header)
        XCTAssertEqual(pongType, "pong")

        try client.send(ShutdownCommand())
        _ = waitWithTimeout(client.process, timeoutSeconds: 5)
        XCTAssertEqual(client.process.terminationStatus, 0)
    }

    /// 손상된(비정상적으로 큰) 프레임 길이 헤더 → error 이벤트 + exit code 2.
    func testIPCMalformedFrameProducesErrorAndExitTwo() throws {
        let cliURL = siblingExecutableURL("DepthEngineCLI")
        guard FileManager.default.fileExists(atPath: cliURL.path) else {
            XCTFail("DepthEngineCLI 실행 파일이 없음")
            return
        }
        let client = try IPCTestClient(cliURL: cliURL)
        defer { client.terminateIfRunning() }
        try expectReadyEvent(client)

        // IPCLimits.maxHeaderBytes(1MiB)를 초과하는 헤더 길이를 선언하는 4바이트 big-endian 프리픽스만
        // 보낸다 — IPCFrameDecoder는 본문을 기다리지 않고 길이 자체만으로 즉시 거부해야 한다(할당 전 검증).
        // IPCFrameEncoder.bigEndianBytes와 동일한 패턴(.bigEndian 변환 후 raw memory copy).
        var oversizeLengthBE = (UInt32(2 * 1024 * 1024)).bigEndian
        let lengthPrefix = Data(bytes: &oversizeLengthBE, count: MemoryLayout<UInt32>.size)
        client.sendRaw(lengthPrefix)

        let frame = try XCTUnwrap(client.waitForFrame(timeoutSeconds: 10), "malformed frame에 대한 오류 이벤트가 도착하지 않음")
        let errorType = try TypeField.peekType(headerData: frame.header)
        XCTAssertEqual(errorType, "error")

        let exitedInTime = waitWithTimeout(client.process, timeoutSeconds: 10)
        XCTAssertTrue(exitedInTime, "손상 프레임 처리 후 프로세스가 종료되어야 함")
        XCTAssertEqual(client.process.terminationStatus, 2, "손상 프레임은 exit code 2여야 함(실측 \(client.process.terminationStatus))")
    }
}
