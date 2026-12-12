// stdout 순수성 린트 — 엔진 라이브러리 소스에 print( 호출이 없는지 정적으로 확인한다 (CLAUDE.md 규칙)
import DepthEngineTestSupport
import Foundation

final class StdoutPurityLintTests: XCTestCase {
    func testEngineSourcesContainNoPrintCalls() throws {
        let thisFile = URL(fileURLWithPath: #filePath)
        // Tests/DepthEngineTests/StdoutPurityLintTests.swift → ../../Sources
        let sourcesRoot = thisFile
            .deletingLastPathComponent() // DepthEngineTests/
            .deletingLastPathComponent() // Tests/
            .deletingLastPathComponent() // DepthEngine/
            .appendingPathComponent("Sources")

        // 라이브러리 타깃만 검사한다 — CLI 도구(FixtureGen/OutputVerify/DepthEngineCLI)는 제외.
        let targets = ["IPCProtocol", "MediaIO", "ModelRuntime", "PostProcessing", "DepthPipeline"]
        let printPattern = try NSRegularExpression(pattern: "\\bprint\\(")

        var violations: [String] = []

        for target in targets {
            let targetDir = sourcesRoot.appendingPathComponent(target)
            guard let enumerator = FileManager.default.enumerator(
                at: targetDir,
                includingPropertiesForKeys: [.isRegularFileKey]
            ) else {
                XCTFail("\(targetDir.path) 디렉토리를 열거할 수 없음")
                continue
            }

            for case let fileURL as URL in enumerator {
                guard fileURL.pathExtension == "swift" else { continue }
                let contents = try String(contentsOf: fileURL, encoding: .utf8)
                for (index, line) in contents.components(separatedBy: .newlines).enumerated() {
                    let range = NSRange(line.startIndex..<line.endIndex, in: line)
                    if printPattern.firstMatch(in: line, range: range) != nil {
                        violations.append("\(fileURL.path):\(index + 1): \(line)")
                    }
                }
            }
        }

        XCTAssertTrue(
            violations.isEmpty,
            "엔진 소스에서 stdout 오염 가능성이 있는 print( 호출 발견:\n\(violations.joined(separator: "\n"))"
        )
    }
}
