// output-verify 실행형 — MediaIO OutputValidator를 감싸는 CLI 래퍼 (테스트/디버그 전용 도구)
import Foundation
import MediaIO

func printUsageAndExit() -> Never {
    FileHandle.standardError.write(Data("사용법: output-verify <file.mp4> --fps <N> [--expected-frames <N>] [--json]\n".utf8))
    exit(2)
}

let arguments = CommandLine.arguments
guard arguments.count >= 2 else {
    printUsageAndExit()
}

let filePath = arguments[1]
var fps: Int?
var expectedFrames: Int?
var jsonOutput = false

var argIndex = 2
while argIndex < arguments.count {
    let arg = arguments[argIndex]
    switch arg {
    case "--fps":
        guard argIndex + 1 < arguments.count, let value = Int(arguments[argIndex + 1]) else {
            printUsageAndExit()
        }
        fps = value
        argIndex += 2
    case "--expected-frames":
        // 리뷰 A6: SOURCE duration에서 유도된 기대 프레임수 — 넘기지 않으면 이 파일 자신의 probe
        // duration으로 폴백한다(자기참조, 단독 CLI 점검용).
        guard argIndex + 1 < arguments.count, let value = Int(arguments[argIndex + 1]) else {
            printUsageAndExit()
        }
        expectedFrames = value
        argIndex += 2
    case "--json":
        jsonOutput = true
        argIndex += 1
    default:
        printUsageAndExit()
    }
}

guard let expectedFps = fps else {
    printUsageAndExit()
}

let url = URL(fileURLWithPath: filePath)
let validator = OutputValidator()

do {
    let report = try await validator.validateCFR(url: url, expectedFps: expectedFps, expectedFrameCount: expectedFrames)
    // pass = 무결성(정렬 후 단조) + 지정 fps에서 CFR + 프레임 수가 기대치에 근접 + presentation 시작이 정확히 0
    // + AVFoundation 자체가 재생 가능하다고 보는지(F15 — PTS만으로는 못 잡는 컨테이너 구조 손상 보강)
    let passed =
        report.monotonicAfterSort && report.isCFR && report.expectedFrameCountOK && report.firstPTSExactZero && report.isPlayable

    // 이 도구는 CLI 유틸리티이며 엔진 IPC stdout이 아니므로 print 사용이 허용된다.
    if jsonOutput {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(report)
        print(String(decoding: data, as: UTF8.self))
    } else {
        print("파일: \(url.path)")
        print("프레임 수: \(report.frameCount) (기대값 \(report.expectedFrameCount), 근접: \(report.expectedFrameCountOK))")
        print("PTS 범위(presentation): \(report.firstPTSSeconds)s ~ \(report.lastPTSSeconds)s (duration \(report.durationSeconds)s)")
        print("첫 PTS 정확히 0: \(report.firstPTSExactZero)")
        print("정렬 후 단조 증가(중복 없음): \(report.monotonicAfterSort)")
        print("고유 delta(초): \(report.uniqueDeltasSeconds)")
        print("CFR(\(report.expectedFps)fps) 여부: \(report.isCFR)")
        print("재생 가능(AVFoundation isPlayable): \(report.isPlayable)")
        print(passed ? "결과: PASS" : "결과: FAIL")
    }

    exit(passed ? 0 : 1)
} catch {
    FileHandle.standardError.write(Data("검증 실패: \(error)\n".utf8))
    exit(1)
}
