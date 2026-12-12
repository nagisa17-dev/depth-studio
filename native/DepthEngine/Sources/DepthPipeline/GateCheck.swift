// architecture.md §8 성능 게이트 판정 — CLI --assert-gates가 소비하는 순수 함수 (리뷰 A15)
import Foundation

public enum GateCheck {
    /// 세 게이트 중 실패한 항목의 설명을 반환한다(빈 배열=전부 통과). 방향 주석:
    /// - uniqueInferenceFps: **낮을수록 나쁨**(처리량 부족) — 30 미만이면 실패.
    /// - realTimeFactor: **높을수록 나쁨**(실시간보다 느림) — 1.0 초과면 실패.
    /// - rollingFpsMin5s: **낮을수록 나쁨**(처리량이 순간적으로 저하) — 30 미만이면 실패.
    public static func failingGates(_ report: BenchmarkReport) -> [String] {
        var failures: [String] = []
        let uniqueInferenceFps = report.uniqueInferenceAvgMs > 0 ? 1000.0 / report.uniqueInferenceAvgMs : 0
        if uniqueInferenceFps < 30 {
            failures.append("uniqueInferenceFps=\(uniqueInferenceFps) < 30")
        }
        if report.realTimeFactor > 1.0 {
            failures.append("realTimeFactor=\(report.realTimeFactor) > 1.0")
        }
        if report.rollingFpsMin5s < 30 {
            failures.append("rollingFpsMin5s=\(report.rollingFpsMin5s) < 30")
        }
        return failures
    }
}
