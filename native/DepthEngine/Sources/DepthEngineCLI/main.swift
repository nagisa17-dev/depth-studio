// DepthEngine CLI 진입점 — `run`/`probe`/`ipc` 서브커맨드 (architecture.md §9, 리뷰 A4/A8/A15, B5/B6)
// stdout은 `probe --json`의 JSON 페이로드와 `ipc` 모드의 이벤트 프레임(플래그 없을 때) 전용이다. 그 외
// 모든 출력(run 진행상황, probe 텍스트 출력, 오류)은 stderr로만 나간다 (프로젝트 CLAUDE.md "엔진 stdout
// 순수성" + 위임 지시사항). 오류는 A8에 따라 stderr에 단일 라인 JSON으로 나간다.
import Dispatch
import DepthPipeline
import Foundation
import IPCProtocol
import MediaIO
import ModelRuntime
import PostProcessing

func logStderr(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

func printUsageAndExit() -> Never {
    logStderr("""
    사용법:
      depth-engine run --input <mp4> --output <mp4> [--model <mlmodelc>] [--max-side 768] \
    [--compute-units all|ane|gpu|cpu] [--style gray|inferno|viridis] [--invert] [--smoothing 0.35] \
    [--preview-sim 0|2|5] [--assert-gates] [--bench-json <path>] [--overlap 0]
      depth-engine probe --input <mp4> [--json]
      depth-engine ipc [--ipc-fd N] [--model <mlmodelc>]
    """)
    exit(2)
}

/// 이 실행파일(DepthEngineCLI 소스 트리) 기준 기본 모델 경로 — resources/models/DepthAnythingV2SmallF16.mlmodelc.
/// 패키징 후에는 --model로 번들 경로를 명시적으로 넘긴다(Phase 4). 개발/벤치용 기본값이다.
func defaultModelURL() -> URL {
    // .build/{debug,release}/DepthEngineCLI 실행 파일 기준 리포지토리 루트를 역산한다.
    let executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
    var candidate = executableURL
    for _ in 0..<6 {
        candidate = candidate.deletingLastPathComponent()
        let modelPath = candidate
            .appendingPathComponent("resources/models/DepthAnythingV2SmallF16.mlmodelc")
        if FileManager.default.fileExists(atPath: modelPath.path) {
            return modelPath
        }
    }
    // 역산 실패 시 현재 작업 디렉토리 기준 상대 경로로 폴백한다.
    return URL(fileURLWithPath: "resources/models/DepthAnythingV2SmallF16.mlmodelc")
}

struct ParsedArgs {
    var input: String?
    var output: String?
    var model: String?
    var maxSide = 768
    var computeUnits = "all"
    var style = "gray"
    var invert = false
    var smoothing = 0.35
    var previewSim = 0
    var assertGates = false
    var benchJSON: String?
    var overlap = 0
    var json = false
    var ipcFd: Int32?
}

func parseArgs(_ arguments: [String]) -> ParsedArgs {
    var parsed = ParsedArgs()
    var index = 0
    while index < arguments.count {
        let arg = arguments[index]
        func nextValue() -> String {
            guard index + 1 < arguments.count else { printUsageAndExit() }
            index += 1
            return arguments[index]
        }
        func nextIntValue() -> Int {
            guard let value = Int(nextValue()) else { printUsageAndExit() }
            return value
        }
        func nextDoubleValue() -> Double {
            guard let value = Double(nextValue()) else { printUsageAndExit() }
            return value
        }
        switch arg {
        case "--input": parsed.input = nextValue()
        case "--output": parsed.output = nextValue()
        case "--model": parsed.model = nextValue()
        case "--max-side": parsed.maxSide = nextIntValue()
        case "--compute-units": parsed.computeUnits = nextValue()
        case "--style": parsed.style = nextValue()
        case "--invert": parsed.invert = true
        case "--smoothing": parsed.smoothing = nextDoubleValue()
        case "--preview-sim": parsed.previewSim = nextIntValue()
        case "--assert-gates": parsed.assertGates = true
        case "--bench-json": parsed.benchJSON = nextValue()
        case "--overlap": parsed.overlap = nextIntValue()
        case "--json": parsed.json = true
        case "--ipc-fd": parsed.ipcFd = Int32(nextIntValue())
        default: printUsageAndExit()
        }
        index += 1
    }
    return parsed
}

// MARK: - A8: 오류 catch 경계 — ANY non-EngineError를 EngineError로 감싼 뒤 stderr에 단일 라인 JSON으로 출력한다.

func emitErrorJSON(_ error: EngineError) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys] // 압축 단일 라인 — prettyPrinted 금지(stderr 한 줄 JSON 계약).
    guard let data = try? encoder.encode(error), let line = String(data: data, encoding: .utf8) else {
        logStderr("[\(error.code.rawValue)] \(error.messageKo)")
        return
    }
    logStderr(line)
}

// MARK: - A4: SIGINT/SIGTERM → CancellationToken.cancel(). 신호 처리는 전용 백그라운드 큐에서(요청 루프 스레드와 무관).

/// 프로세스 전역 수명 동안 신호 소스를 강하게 붙잡아 둔다. 지역 `let`에만 담고 실질적으로 다시 참조하지
/// 않으면, Swift ARC가 "마지막 사용 시점"을 그 지역 스코프 초반으로 판단해 실제 신호가 도착하기 훨씬
/// 전에(긴 비동기 처리가 시작되기도 전에) 객체를 해제해 버릴 수 있다 — 실측으로 재현: `let signalSources
/// = installSignalHandlers(...); _ = signalSources`만으로 SIGINT를 셸에서 직접 보내도 프로세스가 전혀
/// 반응하지 않았다(신호 자체는 이미 SIG_IGN으로 설정된 채 이를 가로챌 DispatchSource가 사라진 상태).
/// 전역 var에 저장하면 이런 지역 스코프 수명 최적화 문제 자체가 없어진다.
private var retainedSignalSources: [DispatchSourceSignal] = []

func installSignalHandlers(onSignal: @escaping () -> Void) {
    let queue = DispatchQueue(label: "depth-studio.signal-handler")
    for sig in [SIGINT, SIGTERM] {
        signal(sig, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: sig, queue: queue)
        source.setEventHandler {
            logStderr("신호(\(sig)) 수신 — 취소 처리 중...")
            onSignal()
        }
        source.resume()
        retainedSignalSources.append(source)
    }
}

func runProbe(_ args: ParsedArgs) async -> Never {
    guard let inputPath = args.input else { printUsageAndExit() }
    let url = URL(fileURLWithPath: inputPath)
    do {
        let result = try await AssetProber().probe(url: url)
        if args.json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(result)
            // stdout은 probe --json 페이로드 전용 허용 구간이다.
            FileHandle.standardOutput.write(data)
            FileHandle.standardOutput.write(Data("\n".utf8))
        } else {
            logStderr("입력: \(url.path)")
            logStderr("길이: \(result.durationSeconds)s")
            logStderr("원본 크기: \(result.naturalWidth)x\(result.naturalHeight), 회전 \(result.rotationDegrees)도")
            logStderr("표시 크기: \(result.displayWidth)x\(result.displayHeight)")
            logStderr("PAR: \(result.pixelAspectRatio), 코덱: \(result.codecFourCC)")
            logStderr("HDR: \(result.isHDR) (primaries=\(result.colorPrimaries ?? "-"), transfer=\(result.transferFunction ?? "-"))")
            logStderr("nominalFrameRate(표시용): \(result.nominalFrameRate)")
        }
        exit(0)
    } catch {
        // A8: catch 경계에서 ANY 오류를 EngineError로 정규화.
        emitErrorJSON(EngineError.wrapping(error))
        exit(1)
    }
}

func runProcess(_ args: ParsedArgs) async -> Never {
    guard let inputPath = args.input, let outputPath = args.output else { printUsageAndExit() }
    guard let computeUnits = ComputeUnitsOption(rawValue: args.computeUnits) else {
        logStderr("알 수 없는 --compute-units 값: \(args.computeUnits) (all|ane|gpu|cpu 중 하나)")
        exit(2)
    }
    guard let style = Colormap(rawValue: args.style) else {
        logStderr("알 수 없는 --style 값: \(args.style) (gray|inferno|viridis 중 하나)")
        exit(2)
    }
    guard [0, 2, 3].contains(args.overlap) else {
        logStderr("--overlap은 0, 2, 3 중 하나여야 합니다.")
        exit(2)
    }
    guard (0.0...0.95).contains(args.smoothing) else {
        logStderr("--smoothing은 0.0~0.95 범위여야 합니다.")
        exit(2)
    }
    guard [0, 2, 5].contains(args.previewSim) else {
        logStderr("--preview-sim은 0, 2, 5 중 하나여야 합니다.")
        exit(2)
    }
    if args.overlap != 0 {
        logStderr("경고: Phase 1/2는 --overlap 값과 무관하게 항상 직렬 실행됩니다(overlap은 이후 Phase 예약).")
    }

    let modelPath = args.model ?? defaultModelURL().path
    let options = RunOptions(
        inputURL: URL(fileURLWithPath: inputPath),
        outputURL: URL(fileURLWithPath: outputPath),
        modelURL: URL(fileURLWithPath: modelPath),
        maxSide: args.maxSide,
        computeUnits: computeUnits,
        style: style,
        invert: args.invert,
        smoothing: args.smoothing,
        previewFps: args.previewSim,
        overlap: args.overlap
    )

    logStderr(
        "처리 시작: \(inputPath) -> \(outputPath) (computeUnits=\(computeUnits.rawValue), maxSide=\(args.maxSide), " +
        "style=\(style.rawValue), smoothing=\(args.smoothing), previewSim=\(args.previewSim))"
    )

    // A4: SIGINT/SIGTERM → 취소. run 서브커맨드는 job이 하나뿐이므로 토큰 하나로 충분하다.
    let cancellationToken = CancellationToken()
    installSignalHandlers { cancellationToken.cancel() }

    do {
        let report = try await PipelineRunner().run(
            options: options,
            cancellationToken: cancellationToken,
            onWarning: { code, message in logStderr("경고[\(code)]: \(message)") },
            onProgress: { update in
                logStderr(
                    "진행: \(update.completed)/\(update.total) inferenceFps=\(update.inferenceFps) " +
                    "outputFps=\(update.outputFps) etaSeconds=\(update.etaSeconds)"
                )
            },
            onPreviewFrame: nil // run 모드는 IPC 이벤트 채널이 없다 — --preview-sim은 비용만 측정하고 폐기한다.
        )
        logStderr(
            "완료: unique=\(report.uniqueFrameCount) output=\(report.outputFrameCount) " +
            "RTF=\(report.realTimeFactor) peakRSS=\(report.peakRSSMB)MB " +
            "inferAvg=\(report.uniqueInferenceAvgMs)ms rollingFpsMin=\(report.rollingFpsMin5s) " +
            "sceneCutResets=\(report.sceneCutResetCount)"
        )
        if let benchJSONPath = args.benchJSON {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(report)
            try data.write(to: URL(fileURLWithPath: benchJSONPath))
            logStderr("bench-json 기록: \(benchJSONPath)")
        }

        // A15: --assert-gates — 플래그가 있을 때만 게이트 미달을 오류로 승격한다.
        if args.assertGates {
            let failures = GateCheck.failingGates(report)
            guard failures.isEmpty else {
                let gateError = EngineError(
                    code: .unknownError,
                    messageKo: "성능 게이트 미달: \(failures.joined(separator: ", "))",
                    recovery: "computeUnits/해상도/스로틀 상태를 점검한 뒤 다시 측정하세요."
                )
                emitErrorJSON(gateError)
                exit(1)
            }
        }
        exit(0)
    } catch {
        let engineError = EngineError.wrapping(error)
        emitErrorJSON(engineError)
        // A4: 취소는 run 모드에서 exit code 3으로 구분한다.
        exit(engineError.code == .cancelled ? 3 : 1)
    }
}

func runIPC(_ args: ParsedArgs) -> Never {
    let eventsHandle: FileHandle
    if let fd = args.ipcFd {
        eventsHandle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
    } else {
        eventsHandle = FileHandle.standardOutput // 플래그 없을 때 기본값 — 이 경로가 테스트 경로다.
    }
    let modelPath = args.model ?? defaultModelURL().path
    let server = IPCServer(eventsHandle: eventsHandle, modelURL: URL(fileURLWithPath: modelPath))

    // A4: SIGINT/SIGTERM → 현재 활성 job(있다면) 취소. ipc 모드는 job마다 별도 토큰을 쓰므로
    // JobCoordinator를 경유한다.
    installSignalHandlers { server.cancelActiveJobFromSignal() }

    server.runBlocking()
}

let allArguments = CommandLine.arguments
guard allArguments.count >= 2 else { printUsageAndExit() }

let subcommand = allArguments[1]
let restArgs = Array(allArguments.dropFirst(2))
let parsed = parseArgs(restArgs)

switch subcommand {
case "run":
    await runProcess(parsed)
case "probe":
    await runProbe(parsed)
case "ipc":
    runIPC(parsed)
default:
    printUsageAndExit()
}
