// IPC 서버 모드 — `depth-engine ipc [--ipc-fd N]` (architecture.md §6/§9, 리뷰 B5)
// 명령은 stdin에서 length-prefixed 프레임으로 들어오고, 이벤트는 지정 fd(플래그 없으면 stdout)로 나간다.
// stdout 순수성 규칙(엔진 소스 print 금지)은 이 파일이 CLI 타깃(DepthEngineCLI)에 속해 있어 lint 대상이
// 아니지만, 그래도 print(를 쓰지 않고 FileHandle.write만 사용한다(이벤트/오류 모두 프레이밍된 바이너리).
import Dispatch
import DepthPipeline
import Foundation
import IPCProtocol
import MediaIO
import ModelRuntime
import PostProcessing

/// 동시 진행 중인 job을 1개로 제한하고 취소 토큰을 안전하게 공유하기 위한 actor(리뷰 A4/B5:
/// "One job at a time"). job 실행 자체(PipelineRunner.run)는 별도 Task에서 돌지만, 이 상태 전이는
/// actor가 직렬화하므로 데이터 레이스가 없다.
actor JobCoordinator {
    private(set) var activeJobId: String?
    private var cancellationToken: CancellationToken?

    /// 새 job을 시작할 수 있으면 true를 반환하고 상태를 점유한다. 이미 진행 중이면 false(호출부가
    /// busy_job 오류를 내보내야 함).
    func tryStart(jobId: String) -> CancellationToken? {
        guard activeJobId == nil else { return nil }
        let token = CancellationToken()
        activeJobId = jobId
        cancellationToken = token
        return token
    }

    func token(for jobId: String) -> CancellationToken? {
        guard activeJobId == jobId else { return nil }
        return cancellationToken
    }

    /// SIGINT/SIGTERM 등 "현재 무엇이 돌고 있든 취소" 경로용 — jobId 일치 확인 없이 즉시 취소한다.
    func cancelActive() {
        cancellationToken?.cancel()
    }

    func finish() {
        activeJobId = nil
        cancellationToken = nil
    }
}

final class IPCServer {
    private let eventsHandle: FileHandle
    /// 이벤트 채널 단일 writer 직렬화 (synthesis A6: "단일 writer actor 직렬화"의 스레드 버전).
    private let eventsLock = NSLock()
    private let decoder = IPCFrameDecoder()
    private let modelURL: URL
    private let jobCoordinator = JobCoordinator()

    init(eventsHandle: FileHandle, modelURL: URL) {
        self.eventsHandle = eventsHandle
        self.modelURL = modelURL
    }

    /// SIGINT/SIGTERM 핸들러가 호출 — 현재 활성 job이 있으면 취소한다.
    func cancelActiveJobFromSignal() {
        Task { await jobCoordinator.cancelActive() }
    }

    /// stdin을 EOF까지 블로킹으로 증분 파싱하며 명령을 순서대로 처리한다. 이 메서드는 반환하지 않는다
    /// (내부에서 항상 exit()로 종료) — 호출부(main.swift)는 별도 스레드 관리 없이 그대로 호출하면 된다.
    /// stdin 읽기는 블로킹 syscall이라 Swift concurrency 협력 스레드풀을 점유하지 않도록, 개별 명령의
    /// 비동기 처리는 세마포어로 브리지해 이 호출 스레드 위에서 순서대로 완료를 기다린다(단, `start`가
    /// 스폰하는 job Task 자체는 백그라운드로 계속 진행된다 — 세마포어는 "커맨드 처리 착수"까지만 기다림).
    func runBlocking() -> Never {
        emit(ReadyEvent()) // 클라이언트가 첫 명령을 보내기 전에 "엔진이 살아서 이벤트 채널이 열렸음"을 신호.
        let stdin = FileHandle.standardInput
        while true {
            let chunk = stdin.availableData
            if chunk.isEmpty {
                if !decoder.assertAtBoundary() {
                    emitError(jobId: nil, code: "malformed_frame", message: "입력 스트림이 프레임 중간에서 끊겼습니다.", recovery: "클라이언트 구현을 확인하세요.")
                    exit(2)
                }
                exit(0)
            }

            let frames: [IPCFrame]
            do {
                frames = try decoder.feed(chunk)
            } catch {
                emitError(jobId: nil, code: "malformed_frame", message: "프레임 디코딩 실패: \(error)", recovery: "클라이언트 구현을 확인하세요.")
                exit(2)
            }

            for frame in frames {
                dispatchBlocking(frame)
            }
        }
    }

    private func dispatchBlocking(_ frame: IPCFrame) {
        let semaphore = DispatchSemaphore(value: 0)
        Task {
            await self.dispatch(frame)
            semaphore.signal()
        }
        semaphore.wait()
    }

    private func dispatch(_ frame: IPCFrame) async {
        let type: String
        do {
            type = try TypeField.peekType(headerData: frame.header)
        } catch {
            emitError(jobId: nil, code: "malformed_frame", message: "헤더 JSON 파싱 실패: \(error)", recovery: "클라이언트 구현을 확인하세요.")
            return
        }
        switch type {
        case "probe": await handleProbe(frame)
        case "start": await handleStart(frame)
        case "cancel": await handleCancel(frame)
        case "shutdown": handleShutdown(frame)
        case "ping": handlePing(frame)
        default:
            emitError(jobId: nil, code: "unknown_message_type", message: "알 수 없는 메시지 타입: \(type)", recovery: "프로토콜 버전을 확인하세요.")
        }
    }

    private func handleProbe(_ frame: IPCFrame) async {
        guard let command = try? JSONDecoder().decode(ProbeCommand.self, from: frame.header) else {
            emitError(jobId: nil, code: "malformed_frame", message: "probe 명령 파싱 실패", recovery: "필드를 확인하세요.")
            return
        }
        // F5: 버전 강제 — 1이 아니면 오류로 즉시 거부한다.
        guard command.version == 1 else {
            emitError(
                jobId: nil, code: "unsupported_version",
                message: "지원하지 않는 프로토콜 버전: \(command.version)", recovery: "클라이언트를 업데이트하세요.",
                requestId: command.requestId
            )
            return
        }
        do {
            let result = try await AssetProber().probe(url: URL(fileURLWithPath: command.inputPath))
            emit(MetadataEvent(
                jobId: "",
                durationSeconds: result.durationSeconds,
                width: result.displayWidth,
                height: result.displayHeight,
                rotationDegrees: result.rotationDegrees,
                sourceFps: result.nominalFrameRate,
                codec: result.codecFourCC,
                requestId: command.requestId
            ))
        } catch {
            let engineError = EngineError.wrapping(error)
            emitError(
                jobId: nil, code: engineError.code.rawValue, message: engineError.messageKo, recovery: engineError.recovery,
                requestId: command.requestId
            )
        }
    }

    private func handleStart(_ frame: IPCFrame) async {
        guard let command = try? JSONDecoder().decode(StartCommand.self, from: frame.header) else {
            emitError(jobId: nil, code: "malformed_frame", message: "start 명령 파싱 실패", recovery: "필드를 확인하세요.")
            return
        }
        // F5: 버전 강제.
        guard command.version == 1 else {
            emitError(jobId: command.jobId, code: "unsupported_version", message: "지원하지 않는 프로토콜 버전: \(command.version)", recovery: "클라이언트를 업데이트하세요.")
            return
        }
        // 설정값 검증 — 잘못된 값은 구조화 오류 이벤트로 즉시 거부한다(job 점유 전). F10: TS mergeSettings와
        // 동일한 전 필드 검증(fps/smoothing 포함)을 여기서도 강제해 검증 로직이 한쪽만 갱신되는 일을 막는다.
        guard command.settings.fps == 30 else {
            emitError(jobId: command.jobId, code: "invalid_settings", message: "지원하지 않는 fps: \(command.settings.fps)", recovery: "fps는 항상 30이어야 합니다.")
            return
        }
        guard command.settings.smoothing.isFinite, (0.0...0.95).contains(command.settings.smoothing) else {
            emitError(jobId: command.jobId, code: "invalid_settings", message: "지원하지 않는 smoothing: \(command.settings.smoothing)", recovery: "0.0~0.95 범위의 유한한 값을 사용하세요.")
            return
        }
        guard let style = Colormap(rawValue: command.settings.style) else {
            emitError(jobId: command.jobId, code: "invalid_settings", message: "알 수 없는 style: \(command.settings.style)", recovery: "gray/inferno/viridis 중 하나를 사용하세요.")
            return
        }
        guard let computeUnits = ComputeUnitsOption(rawValue: command.settings.computeUnits) else {
            emitError(jobId: command.jobId, code: "invalid_settings", message: "알 수 없는 computeUnits: \(command.settings.computeUnits)", recovery: "all/ane/gpu/cpu 중 하나를 사용하세요.")
            return
        }
        guard [0, 512, 768, 1024].contains(command.settings.maxSide) else {
            emitError(jobId: command.jobId, code: "invalid_settings", message: "지원하지 않는 maxSide: \(command.settings.maxSide)", recovery: "0(원본)/512/768/1024 중 하나를 사용하세요.")
            return
        }
        guard [0, 2, 5].contains(command.settings.previewFps) else {
            emitError(jobId: command.jobId, code: "invalid_settings", message: "지원하지 않는 previewFps: \(command.settings.previewFps)", recovery: "0(끄기)/2/5 중 하나를 사용하세요.")
            return
        }
        guard let cancellationToken = await jobCoordinator.tryStart(jobId: command.jobId) else {
            emitError(jobId: command.jobId, code: "busy_job", message: "이미 처리 중인 작업이 있습니다.", recovery: "현재 작업이 끝나거나 취소된 뒤 다시 시도하세요.")
            return
        }

        let jobId = command.jobId
        let options = RunOptions(
            inputURL: URL(fileURLWithPath: command.inputPath),
            outputURL: URL(fileURLWithPath: command.outputPath),
            modelURL: modelURL,
            maxSide: command.settings.maxSide,
            computeUnits: computeUnits,
            style: style,
            invert: command.settings.invert,
            smoothing: command.settings.smoothing,
            previewFps: command.settings.previewFps
        )

        // job 자체는 별도 Task로 백그라운드 진행 — handleStart는 즉시 리턴해 다음 명령을 계속 받는다.
        // (emit/emitError는 제네릭이라 클로저 값으로 추출할 수 없으므로 self를 약하게 캡처해 직접 호출한다.)
        Task { [weak self, jobCoordinator] in
            let startTime = DispatchTime.now()
            do {
                let report = try await PipelineRunner().run(
                    options: options,
                    cancellationToken: cancellationToken,
                    onWarning: { code, message in self?.emit(WarningEvent(jobId: jobId, code: code, message: message)) },
                    onProgress: { update in
                        // F7: 엔진이 실제 겪는 단계(processing/finalizing/verifying)를 그대로 실어보낸다.
                        self?.emit(ProgressEvent(
                            jobId: jobId, phase: update.phase, completed: update.completed, total: update.total,
                            uniqueCompleted: update.uniqueCompleted, outputCompleted: update.outputCompleted,
                            inferenceFps: update.inferenceFps, outputFps: update.outputFps, etaSeconds: update.etaSeconds
                        ))
                    },
                    onPreviewFrame: { jpegData in self?.emit(PreviewEvent(jobId: jobId), jpegData) }
                )
                let elapsed = Double(DispatchTime.now().uptimeNanoseconds - startTime.uptimeNanoseconds) / 1_000_000_000
                self?.emit(CompleteEvent(
                    jobId: jobId, outputPath: options.outputURL.path,
                    uniqueFramesInferred: report.uniqueFrameCount, outputFrames: report.outputFrameCount,
                    elapsedSeconds: elapsed
                ))
            } catch {
                let engineError = EngineError.wrapping(error)
                if engineError.code == .cancelled {
                    self?.emit(CancelledEvent(jobId: jobId))
                } else {
                    self?.emitError(jobId: jobId, code: engineError.code.rawValue, message: engineError.messageKo, recovery: engineError.recovery)
                }
            }
            await jobCoordinator.finish()
        }
    }

    private func handleCancel(_ frame: IPCFrame) async {
        guard let command = try? JSONDecoder().decode(CancelCommand.self, from: frame.header) else {
            emitError(jobId: nil, code: "malformed_frame", message: "cancel 명령 파싱 실패", recovery: "필드를 확인하세요.")
            return
        }
        guard command.version == 1 else {
            emitError(jobId: command.jobId, code: "unsupported_version", message: "지원하지 않는 프로토콜 버전: \(command.version)", recovery: "클라이언트를 업데이트하세요.")
            return
        }
        guard let token = await jobCoordinator.token(for: command.jobId) else {
            // F5: 활성 job과 jobId가 다른(또는 이미 끝난) cancel은 오류가 아니라 경고로 취급하고 무시한다 —
            // 흔한 경합(취소 요청이 job이 이미 끝난 뒤 도착)까지 오류로 보고하면 UI가 불필요하게 놀란다.
            emit(WarningEvent(jobId: command.jobId, code: "no_such_job", message: "취소할 활성 작업이 없습니다(이미 끝났거나 jobId 불일치) — 무시합니다."))
            return
        }
        // F7: finalize 커밋 지점을 지났으면 취소를 받아들이지 않는다 — 데이터 무결성(부분 인코딩 rename 등)을
        // 위해 "마무리 단계에서는 취소 불가"를 명시 정책으로 못박는다.
        guard !token.isCommitted else {
            emit(WarningEvent(jobId: command.jobId, code: "cancel_after_commit", message: "마무리 단계 — 취소 불가"))
            return
        }
        token.cancel()
        // cancelled 이벤트는 job Task 쪽(catch .cancelled 분기)이 실제 취소 완료 시점에 내보낸다 — 여기서는
        // 신호만 보낸다(파이프라인이 다음 취소 체크 지점에서 감지할 때까지 약간의 지연이 있을 수 있음).
    }

    private func handleShutdown(_ frame: IPCFrame) {
        guard let command = try? JSONDecoder().decode(ShutdownCommand.self, from: frame.header) else {
            emitError(jobId: nil, code: "malformed_frame", message: "shutdown 명령 파싱 실패", recovery: "클라이언트 구현을 확인하세요.")
            return
        }
        guard command.version == 1 else {
            emitError(jobId: nil, code: "unsupported_version", message: "지원하지 않는 프로토콜 버전: \(command.version)", recovery: "클라이언트를 업데이트하세요.")
            return
        }
        Task {
            await jobCoordinator.cancelActive()
            // F2: 취소 신호만 보내고 곧장 exit(0)하면 job Task가 catch(.cancelled) 분기에서 partial을 정리할
            // 시간을 얻지 못하고 경합한다(engine이 죽고 partial-*.mp4가 남는 사고 경로). job이 실제로 끝날
            // 때까지 상한을 두고 기다린다.
            let deadline = Date().addingTimeInterval(3.0)
            while Date() < deadline {
                guard await jobCoordinator.activeJobId != nil else { break }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            exit(0)
        }
    }

    private func handlePing(_ frame: IPCFrame) {
        guard let command = try? JSONDecoder().decode(PingCommand.self, from: frame.header) else {
            emitError(jobId: nil, code: "malformed_frame", message: "ping 명령 파싱 실패", recovery: "클라이언트 구현을 확인하세요.")
            return
        }
        guard command.version == 1 else {
            emitError(jobId: nil, code: "unsupported_version", message: "지원하지 않는 프로토콜 버전: \(command.version)", recovery: "클라이언트를 업데이트하세요.")
            return
        }
        emit(PongEvent())
    }

    // MARK: - 이벤트 송신 (단일 writer 직렬화)

    private func emit<T: Encodable>(_ event: T, _ payload: Data = Data()) {
        guard let header = try? JSONEncoder().encode(event) else { return }
        let framed = IPCFrameEncoder.encode(header: header, payload: payload)
        eventsLock.lock()
        eventsHandle.write(framed)
        eventsLock.unlock()
    }

    private func emitError(jobId: String?, code: String, message: String, recovery: String, requestId: String? = nil) {
        emit(ErrorEvent(jobId: jobId, code: code, message: message, recovery: recovery, requestId: requestId))
    }
}
