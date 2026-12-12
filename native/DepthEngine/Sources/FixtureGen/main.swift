// fixture-gen 실행형 — MediaIO FixtureWriter를 감싸는 CLI 래퍼 (테스트 픽스처 생성 전용 도구)
import Foundation
import MediaIO

func printUsageAndExit() -> Never {
    FileHandle.standardError.write(
        Data(
            (
                "사용법: fixture-gen <profileName|all> <outputDir> [--seconds N] [--suffix <suffix>] " +
                "[--size WxH]\n"
            ).utf8
        )
    )
    exit(2)
}

let arguments = CommandLine.arguments
guard arguments.count >= 3 else {
    printUsageAndExit()
}

let profileArg = arguments[1]
let outputDirArg = arguments[2]

var seconds: Double = 5
// 파일명에 붙는 접미사 — 기본 5초 픽스처(<name>.mp4)를 덮어쓰지 않고 다른 길이의 픽스처(예: 60초 벤치용
// <name>_60s.mp4)를 별도로 생성할 때 사용한다.
var suffix = ""
// --size WxH(예: "1920x1080") — 지정하지 않으면 프로파일 기본 크기(640x360)를 그대로 쓴다.
var sizeOverride: (width: Int, height: Int)?
var argIndex = 3
while argIndex < arguments.count {
    let arg = arguments[argIndex]
    switch arg {
    case "--seconds":
        guard argIndex + 1 < arguments.count, let value = Double(arguments[argIndex + 1]) else {
            printUsageAndExit()
        }
        seconds = value
        argIndex += 2
    case "--suffix":
        guard argIndex + 1 < arguments.count else { printUsageAndExit() }
        suffix = arguments[argIndex + 1]
        argIndex += 2
    case "--size":
        guard argIndex + 1 < arguments.count,
              let parsed = FixtureProfile.parseSizeArgument(arguments[argIndex + 1])
        else {
            printUsageAndExit()
        }
        sizeOverride = parsed
        argIndex += 2
    default:
        printUsageAndExit()
    }
}

let outputDirURL = URL(fileURLWithPath: outputDirArg, isDirectory: true)
do {
    try FileManager.default.createDirectory(at: outputDirURL, withIntermediateDirectories: true)
} catch {
    FileHandle.standardError.write(Data("출력 디렉토리 생성 실패: \(error)\n".utf8))
    exit(1)
}

let profileNames = profileArg == "all" ? FixtureProfiles.allNames : [profileArg]

let writer = FixtureWriter()
var exitCode: Int32 = 0

for name in profileNames {
    guard var profile = FixtureProfiles.profile(named: name) else {
        FileHandle.standardError.write(Data("알 수 없는 프로파일: \(name)\n".utf8))
        exitCode = 1
        continue
    }
    if let sizeOverride {
        profile = profile.withSize(width: sizeOverride.width, height: sizeOverride.height)
    }
    let outputURL = outputDirURL.appendingPathComponent("\(name)\(suffix).mp4")
    do {
        let frameCount = try writer.write(profile: profile, durationSeconds: seconds, to: outputURL)
        // 이 도구는 CLI 유틸리티이며 엔진 IPC stdout이 아니므로 print 사용이 허용된다.
        print("\(outputURL.path) (\(frameCount) frames)")
    } catch {
        FileHandle.standardError.write(Data("\(name) 생성 실패: \(error)\n".utf8))
        exitCode = 1
    }
}

exit(exitCode)
